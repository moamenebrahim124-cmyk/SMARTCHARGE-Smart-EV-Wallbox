"""RFID -> ESP32 authentication -> TFT UI hardware test (serial, COM7).

usage:
  python tft_ui_test.py sim    # firmware built with -DRFID_BACKEND=0: drives
                               # the flows with serial `rfid ok|deny`, `grid`, `fault`
  python tft_ui_test.py real   # MFRC522 firmware: you tap the enrolled card,
                               # then a non-enrolled card, when prompted

Checks the screen the firmware reports ("[ui] screen X", printed after each
redraw) and that the contactor is never commanded/closed. Never sends START.
"""
import json
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PORT, BAUD = "COM7", 115200


class Esp:
    def __init__(self):
        self.s = serial.Serial()
        self.s.port, self.s.baudrate, self.s.timeout = PORT, BAUD, 0.1
        self.s.dtr = self.s.rts = False
        self.s.open()
        self.lines, self.run = [], True
        self.lock = threading.Lock()
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                t = line.decode("utf-8", "replace").rstrip("\r")
                with self.lock:
                    self.lines.append((time.time(), t))
                if t.startswith(("[ui]", "[rfid]", "[event]", "[stat]", "[tft")) or "DISPLAY" in t:
                    print("   esp> " + t, flush=True)

    def reset(self):
        with self.lock:
            self.lines.clear()
        self.s.rts = True
        time.sleep(0.15)
        self.s.rts = False

    def send(self, cmd):
        self.s.write((cmd + "\n").encode())

    def mark(self):
        with self.lock:
            return len(self.lines)

    def wait(self, pattern, since=0, timeout=10):
        hit = self.wait_idx(pattern, since, timeout)
        return hit[1] if hit else None

    def wait_idx(self, pattern, since=0, timeout=10):
        """(index, line) of the first match at or after `since`, or None."""
        rx = re.compile(pattern)
        end = time.time() + timeout
        while time.time() < end:
            with self.lock:
                for i in range(since, len(self.lines)):
                    if rx.search(self.lines[i][1]):
                        return i, self.lines[i][1]
            time.sleep(0.05)
        return None

    def screens(self, since=0):
        with self.lock:
            return [t.split("screen ", 1)[1] for _, t in self.lines[since:] if t.startswith("[ui] screen ")]

    def telemetry(self):
        m = self.mark()
        self.send("status")
        t = self.wait(r'^\{.*"charging"', m, 4)
        return json.loads(t) if t else None


results = []
contactor_samples = {"n": 0, "closed": 0}


def check(name, ok, detail):
    results.append((name, ok, detail))
    print(f"\n  {'PASS' if ok else 'FAIL'}  {name}: {detail}\n", flush=True)


def contactor_open(esp, where):
    t = esp.telemetry()
    if not t:
        return False, f"{where}: no telemetry"
    c = t["charging"]
    contactor_samples["n"] += 1
    closed = c.get("contactor") != "OPEN" or c.get("state") == "CHARGING"
    contactor_samples["closed"] += closed
    return not closed, f"{where}: state={c.get('state')} rfid={c.get('rfid')} contactor={c.get('contactor')}"


def boot(esp):
    esp.reset()
    disp = esp.wait(r"\[ui\] display (ready|INIT FAILED)", 0, 15)
    prompt = esp.wait(r"\[ui\] screen SCAN_PROMPT", 0, 20)
    api = esp.wait(r"\[api\] ready", 0, 20)
    ok, c = contactor_open(esp, "after boot")
    check("Boot -> 'SMART EV WALLBOX' / 'Please scan RFID'",
          bool(disp and "ready" in disp and prompt and api and ok),
          f"{disp}; screen after boot: {esp.screens()}; {c}")


def card_flow(esp, name, trigger, want, then=None, timeout=10):
    m = esp.mark()
    trigger()
    got = esp.wait_idx(rf"\[ui\] screen {want}", m, timeout)
    ok_c, c = contactor_open(esp, f"on {want}")
    seq = esp.screens(m)
    ok = bool(got) and "CHECKING" in seq and ok_c
    if then:
        # Must come AFTER the `want` screen (not an earlier prompt).
        back = esp.wait_idx(rf"\[ui\] screen {then}", got[0] + 1, 8) if got else None
        seq = esp.screens(m)
        ok = ok and bool(back)
    check(name, ok, f"screens: {' -> '.join(seq) or '(none)'}; {c}")


def sim():
    esp = Esp()
    boot(esp)
    card_flow(esp, "Valid card -> 'Access Granted' / 'Charging Ready'", lambda: esp.send("rfid ok"), "ACCESS_GRANTED")
    # READY ignores further cards; restart to get back to the prompt.
    boot(esp)
    card_flow(esp, "Invalid card -> 'Access Denied' / 'Invalid Card' -> back to prompt",
              lambda: esp.send("rfid deny"), "ACCESS_DENIED", then="SCAN_PROMPT")
    m = esp.mark()
    esp.send("grid off")
    g1 = esp.wait(r"\[ui\] screen NO_GRID", m, 8)
    esp.send("grid on")
    g2 = esp.wait(r"\[ui\] screen SCAN_PROMPT", m, 8)
    check("Grid off/on -> 'Grid unavailable' -> prompt", bool(g1 and g2), f"screens: {' -> '.join(esp.screens(m))}")
    m = esp.mark()
    esp.send("fault RFID_READER on")
    f1 = esp.wait(r"\[ui\] screen READER_ERROR", m, 8)
    esp.send("fault RFID_READER off")
    f2 = esp.wait(r"\[ui\] screen SCAN_PROMPT", m, 8)
    check("Reader fault -> 'RFID reader error' -> prompt", bool(f1 and f2), f"screens: {' -> '.join(esp.screens(m))}")
    finish(esp)


def real():
    esp = Esp()
    boot(esp)
    print("\n>>> TAP THE ENROLLED CARD on the reader now (waiting up to 120 s), then remove it.\n", flush=True)
    m = esp.mark()
    card_flow(esp, "Enrolled card -> 'Access Granted' / 'Charging Ready'", lambda: None, "ACCESS_GRANTED", timeout=120)
    # A card still on the reader at reboot would be scanned again at boot.
    print("\n>>> REMOVE THE CARD from the reader (the ESP32 reboots once it is gone).\n", flush=True)
    esp.wait(r"\[rfid\] card removed", m, 120)
    boot(esp)
    print("\n>>> TAP THE NON-ENROLLED CARD now (waiting up to 120 s), then remove it.\n", flush=True)
    card_flow(esp, "Unknown card -> 'Access Denied' / 'Invalid Card' -> back to prompt", lambda: None,
              "ACCESS_DENIED", then="SCAN_PROMPT", timeout=120)
    finish(esp)


def finish(esp):
    stats = [t for _, t in esp.lines if t.startswith("[stat]")]
    bad_stat = [t for t in stats if "contactor=OPEN" not in t]
    check("Relay/contactor never activated",
          contactor_samples["closed"] == 0 and not bad_stat and contactor_samples["n"] > 0,
          f"{contactor_samples['n']} telemetry samples, CLOSED/CHARGING {contactor_samples['closed']}x; "
          f"{len(stats)} [stat] lines, {len(bad_stat)} not OPEN; START never sent")
    esp.run = False
    n = sum(ok for _, ok, _ in results)
    print("=" * 70)
    for name, ok, _ in results:
        print(f"  {'PASS' if ok else 'FAIL'}  {name}")
    print(f"  => {n}/{len(results)} passed")


if __name__ == "__main__":
    {"sim": sim, "real": real}[sys.argv[1]]()
