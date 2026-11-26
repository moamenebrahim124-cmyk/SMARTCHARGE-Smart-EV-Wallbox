"""Relay control logic check over serial (simulated-RFID wallbox build, real relay on GPIO12).

usage: python relay_logic_check.py

Drives the real firmware state machine with simulated cards (`rfid ok|deny`) and
protocol commands (`json {...}`), and checks the relay from the firmware's own
relay log ("[relay] ON/OFF ...") and telemetry (contactor). The relay output is
REAL (GPIO12 → BC547 → relay module); a physical click can only be confirmed by
a person at the bench. Relay contacts must be unconnected (no 230 V).
"""
import json
import re
import sys
import threading
import time
import uuid

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
results = []


class Esp:
    def __init__(self):
        self.s = serial.Serial()
        self.s.port, self.s.baudrate, self.s.timeout = "COM7", 115200, 0.1
        self.s.dtr = self.s.rts = False
        self.s.open()
        self.lines, self.run = [], True
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                t = raw.decode("utf-8", "replace").strip()
                self.lines.append(t)
                if t.startswith(("[relay]", "[cmd]", "[event]", "[wdt]")):
                    print("   esp> " + t, flush=True)

    def mark(self):
        return len(self.lines)

    def since(self, m):
        return self.lines[m:]

    def wait(self, pat, m, timeout=8):
        rx, end = re.compile(pat), time.time() + timeout
        while time.time() < end:
            for l in self.lines[m:]:
                if rx.search(l):
                    return l
            time.sleep(0.05)
        return None

    def send(self, line):
        self.s.write((line + "\n").encode())

    def cmd(self, cmd, args=None, cid=None):
        cid = cid or f"rl-{uuid.uuid4().hex[:10]}"
        m = self.mark()
        body = {"v": 1, "type": "cmd", "id": cid, "cmd": cmd}
        if args:
            body["args"] = args
        self.send("json " + json.dumps(body))
        l = self.wait(r'"type":"ack".*"id":"' + re.escape(cid) + '"', m, 4) or self.wait(r'"id":"' + re.escape(cid) + '".*"type":"ack"', m, 1)
        return json.loads(l) if l else {"ok": None, "reason": "no ack"}

    def status(self):
        m = self.mark()
        self.send("status")
        l = self.wait(r'^\{.*"charging"', m, 4)
        return json.loads(l)["charging"] if l else {}

    def reset(self):
        self.s.rts = True
        time.sleep(0.15)
        self.s.rts = False


def check(name, ok, detail):
    results.append((name, ok))
    print(f"\n  {'PASS' if ok else 'FAIL'}  {name}: {detail}\n", flush=True)


def relay_on_lines(esp, m):
    return [l for l in esp.since(m) if l.startswith("[relay] ON")]


def main():
    esp = Esp()
    m = esp.mark()
    esp.reset()
    init = esp.wait(r"\[relay\] init GPIO12 driven LOW", m, 10)
    wdt = esp.wait(r"\[wdt\] loop watchdog enabled", m, 25)
    esp.wait(r"\[ui\] screen SCAN_PROMPT", m, 15)
    st = esp.status()
    check("1 Boot: relay OFF", bool(init and wdt) and st.get("contactor") == "OPEN" and not relay_on_lines(esp, m),
          f"{init}; {wdt}; contactor={st.get('contactor')}; relay ON lines during boot: {len(relay_on_lines(esp, m))}")

    m = esp.mark()
    a = esp.cmd("START_CHARGING")
    check("2 START without any card is refused, relay stays OFF", a.get("ok") is False and not relay_on_lines(esp, m),
          f"ack={a.get('reason')}")

    m = esp.mark()
    esp.send("rfid deny")
    esp.wait(r"RFID_DENIED", m, 6)
    a = esp.cmd("START_CHARGING", {"authId": "deadbeef"})
    check("3 Unauthorized card: START refused, relay stays OFF", a.get("ok") is False and not relay_on_lines(esp, m),
          f"ack={a.get('reason')}")
    time.sleep(4.5)  # denied state clears

    m = esp.mark()
    esp.send("rfid ok")
    esp.wait(r"RFID_ACCEPTED", m, 6)
    time.sleep(0.6)
    auth = esp.status().get("authId")
    time.sleep(2.5)
    no_auto = not relay_on_lines(esp, m)
    a_bad = esp.cmd("START_CHARGING", {"authId": "00000000"})
    check("4 Authorized card alone never switches the relay; wrong authId refused",
          bool(auth) and no_auto and a_bad.get("reason") == "STALE_AUTHORIZATION" and not relay_on_lines(esp, m),
          f"authId={auth}; relay ON lines after grant (no START): {len(relay_on_lines(esp, m))}; wrong authId → {a_bad.get('reason')}")

    m = esp.mark()
    a = esp.cmd("START_CHARGING", {"authId": auth})
    on = esp.wait(r"\[relay\] ON", m, 3)
    time.sleep(0.6)
    st = esp.status()
    check("5 Authorized START → relay ON", a.get("ok") is True and bool(on) and st.get("contactor") == "CLOSED",
          f"ack ok={a.get('ok')}; {on}; contactor={st.get('contactor')} state={st.get('state')}")

    time.sleep(3)
    m = esp.mark()
    a = esp.cmd("STOP_CHARGING")
    off = esp.wait(r"\[relay\] OFF", m, 3)
    st = esp.status()
    check("6 STOP → relay OFF", a.get("ok") is True and bool(off) and st.get("contactor") == "OPEN",
          f"ack ok={a.get('ok')}; {off}; contactor={st.get('contactor')} state={st.get('state')}")

    m = esp.mark()
    a = esp.cmd("START_CHARGING", {"authId": auth})
    check("7 Replayed START (same authId, new command) refused, relay stays OFF",
          a.get("ok") is False and not relay_on_lines(esp, m), f"ack={a.get('reason')}")

    # Fault while ON → relay OFF.
    time.sleep(2.2)  # minimum OFF time
    m = esp.mark()
    esp.send("rfid ok")
    esp.wait(r"RFID_ACCEPTED", m, 6)
    time.sleep(0.6)
    auth2 = esp.status().get("authId")
    esp.cmd("START_CHARGING", {"authId": auth2})
    on2 = esp.wait(r"\[relay\] ON", m, 3)
    time.sleep(2)
    m2 = esp.mark()
    esp.send("fault CURRENT_SENSOR on")
    off2 = esp.wait(r"\[relay\] (FORCED )?OFF", m2, 5)
    st = esp.status()
    esp.send("fault CURRENT_SENSOR off")
    time.sleep(1)
    esp.send("clear")
    check("8 Safety fault while ON → relay OFF", bool(on2 and off2) and st.get("contactor") == "OPEN",
          f"{on2}; on fault: {off2}; contactor={st.get('contactor')} state={st.get('state')}")

    # Reset while ON → relay OFF at boot.
    time.sleep(3)
    m = esp.mark()
    esp.send("rfid ok")
    esp.wait(r"RFID_ACCEPTED", m, 6)
    time.sleep(0.6)
    auth3 = esp.status().get("authId")
    esp.cmd("START_CHARGING", {"authId": auth3})
    on3 = esp.wait(r"\[relay\] ON", m, 3)
    time.sleep(1.5)
    m2 = esp.mark()
    esp.reset()
    init2 = esp.wait(r"\[relay\] init GPIO12 driven LOW", m2, 10)
    esp.wait(r"\[ui\] screen SCAN_PROMPT", m2, 15)
    st = esp.status()
    check("9 ESP32 reset while relay ON → relay OFF after boot, no restart",
          bool(on3 and init2) and st.get("contactor") == "OPEN" and st.get("state") == "IDLE" and not relay_on_lines(esp, m2),
          f"{on3}; after reset: {init2}; state={st.get('state')} contactor={st.get('contactor')}")

    esp.run = False
    n = sum(ok for _, ok in results)
    print("=" * 70)
    for name, ok in results:
        print(f"  {'PASS' if ok else 'FAIL'}  {name}")
    print(f"  => {n}/{len(results)} passed  (logic only; a physical click needs a person at the bench)")


if __name__ == "__main__":
    main()
