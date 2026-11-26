"""DEMO rehearsal (DEMO_MODE=1 firmware, relay ENABLED, contactor outputs unconnected), COM7.

usage:  python demo_rehearsal.py

Interactive: you tap the Owner card when asked, use the app when asked, and type
y/n to confirm what you hear (relay + contactor click) and see (TFT, app).
GPIO12 may be HIGH only while CHARGING. Results: test_results/run_demo_<ts>/.
"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_demo_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results = []


class Esp:
    def __init__(self):
        self.s = serial.Serial(); self.s.port, self.s.baudrate, self.s.timeout = "COM7", 115200, 0.1
        self.s.dtr = self.s.rts = False; self.s.open()
        self.lines, self.lock, self.run, self.cid = [], threading.Lock(), True, 0
        self.bad_high = []  # gpio12=1 while not CHARGING
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                t = raw.decode("utf-8", "replace").rstrip("\r")
                LOG.write(f"{time.time():.2f} {t}\n"); LOG.flush()
                if "gpio12=1" in t and "state=CHARGING" not in t: self.bad_high.append(t)
                with self.lock: self.lines.append((time.time(), t))

    def mark(self):
        with self.lock: return len(self.lines)

    def wait(self, pat, timeout, m):
        rx, end = re.compile(pat), time.time() + timeout
        while time.time() < end:
            with self.lock: seg = self.lines[m:]
            for ts, t in seg:
                if rx.search(t): return ts, t
            time.sleep(0.05)
        return None, None

    def send(self, c): self.s.write((c + "\n").encode())

    def status(self):
        m = self.mark(); self.send("status")
        _, t = self.wait(r'^\{"v":1,"type":"telemetry"', 3, m)
        try: return json.loads(t) if t else {}
        except json.JSONDecodeError: return {}

    def cmd(self, name, args=None):
        self.cid += 1; m = self.mark()
        self.send("json " + json.dumps({"v": 1, "type": "cmd", "id": f"demo-{self.cid}-{int(time.time())}", "cmd": name, "args": args or {}}))
        _, t = self.wait(r'"type":"ack"', 3, m)
        return json.loads(t) if t else {}


def rec(item, ok, detail=""):
    results.append({"item": item, "result": "PASS" if ok else "FAIL", "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {item}  {detail}", flush=True)


def ask(q):
    while True:
        a = input(f"\n>>> {q} [y/n]: ").strip().lower()
        if a in ("y", "n"): return a == "y"


def prompt(text):
    print("\n" + "=" * 72 + f"\n>>> {text}\n" + "=" * 72, flush=True)


def state(st): return st.get("charging", {}).get("state")


def grant(e, timeout=60):
    prompt("Tap the OWNER card, hold 1 s, remove it")
    m = e.mark()
    _, g = e.wait(r"\[ui\] screen ACCESS_GRANTED", timeout, m)
    time.sleep(0.5)
    return bool(g), e.status().get("charging", {}).get("authId")


def start(e, auth):
    m = e.mark()
    ack = e.cmd("START_CHARGING", {"authId": auth})
    ts_on, on = e.wait(r"\[relay\] ON .*GPIO12=HIGH", 3, m)
    return ack, ts_on, on, m


def main():
    e = Esp()
    print(f"log: {OUT}")
    m = e.mark(); e.s.rts = True; time.sleep(0.15); e.s.rts = False
    _, b = e.wait(r"DEMO MODE - NO LOAD CONNECTED", 10, m)
    _, r = e.wait(r"RELAY: ENABLED GPIO12 \(DEMO_MODE", 3, m)
    _, low = e.wait(r"\[relay\] init GPIO12 driven LOW", 3, m)
    rec("1 Boot banner: DEMO MODE / relay enabled (demo limits) / GPIO12 LOW at boot", bool(b and r and low), "")
    e.wait(r"\[meter\] I_house", 25, m); time.sleep(3)
    rec("1b TFT boot + idle screen (normal product UI, no 'DEMO' text)", ask("TFT showed 'Starting...' at boot and now 'Please scan RFID' with live V/Hz/I* and 'LM: house CT not installed' - and NO 'DEMO' text anywhere?"))

    # 2 — live V / Hz vs the VA-Protector
    vs, fs = [], []
    for _ in range(10):
        mm = e.status().get("measurements", {})
        if mm.get("voltageV"): vs.append(mm["voltageV"]); fs.append(mm.get("frequencyHz") or 0)
        time.sleep(1)
    ref = float(input("\n>>> Read the VA-Protector voltage now and type it (V): ").strip())
    vm = sum(vs) / len(vs) if vs else float("nan")
    err = (vm - ref) / ref * 100
    rec(f"2 Live V vs VA-Protector: {vm:.1f} V vs {ref:.0f} V ({err:+.1f} %), f {min(fs):.2f}-{max(fs):.2f} Hz",
        bool(vs) and abs(err) <= 2.0 and 49.5 <= min(fs) and max(fs) <= 50.5, f"V windows {min(vs):.1f}-{max(vs):.1f}")

    # 3 — load management status
    lm = e.status().get("loadManagement", {})
    rec("3 LM status: UNAVAILABLE, 'House CT not installed'", lm.get("state") == "UNAVAILABLE" and "not installed" in (lm.get("reason") or ""), str(lm))

    # 4 — card granted, START (stands in for the app here), click, charging screen, card STOP
    ok, auth = grant(e)
    rec("4 Owner card -> CHECKING -> ACCESS_GRANTED", ok, f"authId={auth}")
    ack, ts_on, on, m = start(e, auth)
    st = e.status()
    rec("5 START -> CHARGING, GPIO12 HIGH", ack.get("ok") is True and bool(on) and state(st) == "CHARGING", f"{ack} {on}")
    rec("5b Relay click + contactor clunk on START", ask("Did you hear the relay click AND the contactor clunk?"))
    time.sleep(4)
    st = e.status(); mm = st.get("measurements", {})
    rec("6 Charging: live I + energy shown (telemetry)", mm.get("currentA") is not None and mm.get("energyWh") is not None,
        f"I={mm.get('currentA')} A  E={mm.get('energyWh')} Wh")
    rec("6b TFT charging screen: V/Hz/I*, kWh, EGP, countdown", ask("TFT shows CHARGING, 'Relay ON', V/Hz/I with a small *, and kWh + EGP + 'stop in Ns'?"))
    prompt("Tap the SAME OWNER card to STOP")
    m2 = e.mark()
    ts_off, off = e.wait(r"\[relay\] OFF", 20, m2)
    st = e.status()
    rec("7 Card STOP -> relay OFF, session ended", bool(off) and state(st) in ("COMPLETED", "IDLE"), f"{off} state={state(st)}")
    rec("7b Click on STOP + TFT 'COMPLETED / Stopped'", ask("Did you hear the click on STOP and does the TFT show COMPLETED / 'Stopped - tap card to charge again'?"))

    # 8 — app START / STOP (user)
    prompt("APP TEST: tap the OWNER card, then press START in the app. After ~10 s press STOP in the app.")
    m3 = e.mark()
    _, a_on = e.wait(r"\[relay\] ON .*GPIO12=HIGH", 120, m3)
    _, a_off = e.wait(r"Charging stopped from the app", 120, m3) if a_on else (None, None)
    rec("8 App START -> relay ON, app STOP -> relay OFF", bool(a_on and a_off), f"{a_on} | {a_off}")
    rec("8b App 1.2.0 shows live data, current with *", ask("App 1.2.0: live V/Hz/I (current shown as 'A*'), energy and cost, NO demo banner?"))

    # 9 — 60 s auto-stop
    time.sleep(3)
    ok, auth = grant(e)
    ack, ts_on, on, m = start(e, auth)
    print("waiting for the 60 s demo auto-stop ...", flush=True)
    ts_auto, auto = e.wait(r"Demo auto-stop after 60 s", 75, m)
    ts_off, off = e.wait(r"\[relay\] OFF", 3, m)
    dur = (ts_off - ts_on) if (ts_off and ts_on) else -1
    rec(f"9 Auto-stop after 60 s: relay ON for {dur:.1f} s", bool(auto and off) and 59.0 <= dur <= 62.0, f"{auto}")

    # 10 — over-voltage while charging (meter test, not persisted)
    time.sleep(3)
    ok, auth = grant(e)
    ack, ts_on, on, m = start(e, auth)
    time.sleep(3)
    m4 = e.mark(); t0 = time.time(); e.send("meter test vscale 1.15")
    ts_off, off = e.wait(r"\[relay\] (OFF|FORCED OFF)", 5, m4)
    st = e.status()
    rec(f"10 Over-voltage (x1.15) while charging: relay OFF after {((ts_off or t0) - t0):.2f} s, FAULT",
        bool(off) and "VOLTAGE_OUT_OF_RANGE" in st.get("charging", {}).get("faults", []), f"{off}")
    e.send("meter test off")
    e.wait(r"Fault cleared: VOLTAGE_OUT_OF_RANGE", 8, m4)

    # 11 — SENSOR_FAULT while charging
    time.sleep(3)
    ok, auth = grant(e)
    ack, ts_on, on, m = start(e, auth)
    time.sleep(3)
    m5 = e.mark(); t0 = time.time(); e.send("meter test force v mid")
    ts_off, off = e.wait(r"\[relay\] (OFF|FORCED OFF)", 5, m5)
    _, sf = e.wait(r"Sensor data implausible", 5, m5)
    rec(f"11 SENSOR_FAULT (forced V midpoint) while charging: relay OFF after {((ts_off or t0) - t0):.2f} s, SENSOR_FAULT raised",
        bool(off and sf), f"{sf}")
    rec("11b TFT FAULT screen with fault name", ask("TFT shows FAULT in red with the fault name?"))
    e.send("meter test off")
    e.wait(r"Fault cleared: SENSOR_FAULT", 8, m5)

    rec("12 GPIO12 HIGH only while CHARGING (whole run)", not e.bad_high, f"{len(e.bad_high)} bad lines")
    e.run = False
    print(f"\n{sum(r['result'] == 'PASS' for r in results)}/{len(results)} PASS   {OUT}")
    json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
