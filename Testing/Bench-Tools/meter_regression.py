"""Regression: real meter (METER_ADC) + RELAY_HW_DISABLED=1 wallbox firmware (COM7).

usage:  python meter_regression.py

Needs the user at the bench with the enrolled Owner card and one non-enrolled
card (prompts appear in this window). The relay is hard-disabled in this build:
any [stat] line with gpio12=1 is an immediate FAIL.

Checks: boot banner/interlock, sensor status + calibration, telemetry flags and
live voltage, RFID grant/deny, START -> CHARGING (relay logic only, GPIO12 LOW),
card-tap stop, no-load completion with the real (zero) current, TFT screens.
Results: test_results/run_meter_<timestamp>/ (log.txt, results.json).
"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PORT, BAUD = "COM7", 115200
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_meter_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results = []


class Esp:
    def __init__(self):
        self.s = serial.Serial()
        self.s.port, self.s.baudrate, self.s.timeout = PORT, BAUD, 0.1
        self.s.dtr = self.s.rts = False
        self.s.open()
        self.lines, self.run, self.lock = [], True, threading.Lock()
        self.gpio_high = []
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                t = raw.decode("utf-8", "replace").rstrip("\r")
                LOG.write(f"{time.strftime('%H:%M:%S')} {t}\n"); LOG.flush()
                if "gpio12=1" in t:
                    self.gpio_high.append(t)
                    print("!!! GPIO12 HIGH seen:", t)
                with self.lock:
                    self.lines.append(t)

    def mark(self):
        with self.lock:
            return len(self.lines)

    def since(self, m):
        with self.lock:
            return list(self.lines[m:])

    def wait(self, pattern, timeout, m=None):
        m = self.mark() if m is None else m
        end = time.time() + timeout
        rx = re.compile(pattern)
        while time.time() < end:
            for t in self.since(m):
                if rx.search(t):
                    return t
            time.sleep(0.05)
        return None

    def send(self, cmd):
        self.s.write((cmd + "\n").encode())

    def status(self):
        m = self.mark()
        self.send("status")
        t = self.wait(r'^\{"v":', 3, m)
        try:
            return json.loads(t) if t else None
        except json.JSONDecodeError:
            return None

    def reset(self):
        self.s.rts = True; time.sleep(0.15); self.s.rts = False


def rec(item, ok, detail=""):
    results.append({"item": item, "result": "PASS" if ok else "FAIL", "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {item}  {detail}")


def prompt(text):
    print("\n" + "=" * 70 + f"\n>>> {text}\n" + "=" * 70)


def state(e):
    st = e.status()
    return (st or {}).get("charging", {}).get("state"), st


def main():
    e = Esp()
    print(f"log: {OUT}")
    # ---- Boot ----
    m = e.mark()
    e.reset()
    banner = e.wait(r"RELAY: HW DISABLED", 8, m)
    rec("B1 boot banner shows RELAY HW DISABLED", bool(banner), banner or "")
    t = e.wait(r"RELAY_HW_DISABLED=1: GPIO12 held LOW", 2, m)
    rec("B2 relay init: GPIO12 held LOW permanently", bool(t), t or "")
    t = e.wait(r"MEASUREMENT: REAL ADC1", 2, m)
    rec("B3 boot banner shows REAL measurement", bool(t), t or "")
    t = e.wait(r"\[ui\] display ready", 10, m)
    rec("B4 TFT ready", bool(t), t or "")
    mv = e.wait(r"\[meter\] V ", 20, m)
    mi = e.wait(r"\[meter\] I_car", 2, m)
    mh = e.wait(r"\[meter\] I_house", 2, m)
    rec("B5 V sensor OK, factor 869.1 (reference)", bool(mv and " OK " in mv and "869.1" in mv and "reference" in mv), mv or "")
    rec("B6 car CT OK, 50 A/V (nominal, uncalibrated)", bool(mi and " OK " in mi and "50.000" in mi and "nominal" in mi), mi or "")
    rec("B7 house CT not installed -> unavailable (not fabricated)", bool(mh and " OK " not in mh), mh or "")
    t = e.wait(r"\[ui\] screen SCAN_PROMPT", 20, m)
    rec("B8 TFT idle screen 'Please scan RFID'", bool(t), t or "")

    # ---- Telemetry ----
    time.sleep(2)
    s, st = state(e)
    hw = (st or {}).get("device", {}).get("hw", {})
    meas = (st or {}).get("measurements", {})
    rec("T1 telemetry hw.relay = DISABLED", hw.get("relay") == "DISABLED", str(hw))
    rec("T2 telemetry measurement REAL, currentCal NOMINAL",
        hw.get("measurement") == "REAL" and hw.get("currentCal") == "NOMINAL", str(hw))
    v = meas.get("voltageV")
    rec("T3 telemetry voltage 227 +/- 2 V", v is not None and abs(v - 227) <= 2, f"V={v}")
    rec("T4 telemetry current 0 A (no load, relay off)", meas.get("currentA") == 0, f"I={meas.get('currentA')}")
    f = meas.get("frequencyHz")
    rec("T5 telemetry frequency 49.5-50.5 Hz", f is not None and 49.5 <= f <= 50.5, f"f={f}")
    rec("T6 state IDLE, no faults", s == "IDLE" and not st["charging"]["faults"], f"state={s} faults={st['charging']['faults'] if st else None}")
    t = e.wait(r"\[stat\]", 12)
    rec("T7 [stat]: gpio12=0, grid=1", bool(t and "gpio12=0" in t and "grid=1" in t), t or "")

    # ---- Unknown card ----
    prompt("Tap the NON-ENROLLED card on the reader now (60 s)")
    m = e.mark()
    t = e.wait(r"\[ui\] screen ACCESS_DENIED", 60, m)
    rec("R1 unknown card -> ACCESS_DENIED screen", bool(t), t or "")
    e.wait(r"\[ui\] screen SCAN_PROMPT", 10)
    prompt("Remove the card. Wait ...")
    time.sleep(3)

    # ---- Owner card -> READY -> START -> card-tap stop ----
    prompt("Tap the OWNER (enrolled) card now and keep it there 1 s, then remove it (60 s)")
    m = e.mark()
    chk = e.wait(r"\[ui\] screen CHECKING", 60, m)
    gr = e.wait(r"\[ui\] screen ACCESS_GRANTED", 10, m)
    rec("R2 owner card -> CHECKING -> ACCESS_GRANTED", bool(chk and gr), f"{chk} | {gr}")
    s, st = state(e)
    auth = (st or {}).get("charging", {}).get("authId")
    rec("R3 state READY with authId", s == "READY" and bool(auth), f"state={s} authId={auth}")
    time.sleep(2.5)  # relay min-OFF time after boot is long over; give the user time to remove the card
    m = e.mark()
    e.send('json {"v":1,"type":"cmd","id":"reg-start-1","cmd":"START_CHARGING","args":{"authId":"%s"}}' % auth)
    ack = e.wait(r'"type":"ack"', 3, m)
    rec("S1 START accepted", bool(ack and '"ok":true' in ack), ack or "")
    logic = e.wait(r"\[relay\] logic ON .*RELAY_HW_DISABLED, GPIO12 stays LOW", 3, m)
    rec("S2 relay logic ON, GPIO12 stays LOW (log)", bool(logic), logic or "")
    s, st = state(e)
    rec("S3 state CHARGING (contactor feedback simulated)", s == "CHARGING", f"state={s}")
    scr = e.wait(r"\[ui\] screen STATUS", 3, m)
    rec("S4 TFT status screen", bool(scr), scr or "")
    prompt("Tap the SAME OWNER card again now to STOP (15 s)")
    m2 = e.mark()
    off = e.wait(r"\[relay\] OFF|\[relay\] FORCED OFF", 15, m2)
    s, st = state(e)
    rec("S5 card tap stops the session, relay logic OFF", bool(off) and s != "CHARGING", f"{off} state={s}")
    t = e.wait(r"\[stat\]", 12)
    rec("S6 [stat] after stop: gpio12=0", bool(t and "gpio12=0" in t), t or "")

    # ---- No-load completion with real current ----
    prompt("Remove the card. Then tap the OWNER card once more and remove it (60 s)")
    time.sleep(2)
    m = e.mark()
    gr = e.wait(r"\[ui\] screen ACCESS_GRANTED", 60, m)
    s, st = state(e)
    auth = (st or {}).get("charging", {}).get("authId")
    time.sleep(2.5)
    m = e.mark()
    e.send('json {"v":1,"type":"cmd","id":"reg-start-2","cmd":"START_CHARGING","args":{"authId":"%s"}}' % auth)
    ack = e.wait(r'"type":"ack"', 3, m)
    print("waiting ~25 s for no-load completion (real current is 0 A) ...")
    t = e.wait(r"Vehicle finished charging|CHARGING_STOPPED", 30, m)
    s, st = state(e)
    rec("N1 no-load completion after 20 s with real I=0 A", bool(ack and '"ok":true' in ack and t) and s == "COMPLETED",
        f"ack={bool(ack)} {t} state={s}")
    stats = [l for l in e.since(m) if l.startswith("[stat]")]
    rec("N2 every [stat] during the session: gpio12=0", bool(stats) and all("gpio12=0" in l for l in stats),
        f"{len(stats)} stat lines")

    # ---- Summary ----
    rec("X1 GPIO12 never HIGH during the whole run", not e.gpio_high, f"{len(e.gpio_high)} HIGH lines")
    e.run = False
    passed = sum(r["result"] == "PASS" for r in results)
    print(f"\n{passed}/{len(results)} PASS   results: {OUT}")
    json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
