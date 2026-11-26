"""Fault-rule test on the real-meter firmware (RELAY_HW_DISABLED=1 build), COM7.

usage:  python meter_fault_injection.py

Uses the bench hooks `meter test vscale|force|off` (not persisted). Checks:
  OV  : voltage x1.15 (~262 V)  -> VOLTAGE_OUT_OF_RANGE after 5 valid windows, FAULT; clears when back
  UV  : voltage x0.88 (~200 V)  -> VOLTAGE_OUT_OF_RANGE, clears when back
  SF-V: force V MIDPOINT_OUT    -> windows invalid, SENSOR_FAULT (not OV), V reported null; clears
  SF-I: force I_car CLIPPING    -> SENSOR_FAULT; clears
  GPIO12 must stay 0 throughout.
"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_faults_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results = []


class Esp:
    def __init__(self):
        self.s = serial.Serial(); self.s.port, self.s.baudrate, self.s.timeout = "COM7", 115200, 0.1
        self.s.dtr = self.s.rts = False; self.s.open()
        self.lines, self.lock, self.run, self.high = [], threading.Lock(), True, []
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                t = raw.decode("utf-8", "replace").rstrip("\r")
                LOG.write(f"{time.strftime('%H:%M:%S')} {t}\n"); LOG.flush()
                if "gpio12=1" in t: self.high.append(t)
                with self.lock: self.lines.append(t)

    def mark(self):
        with self.lock: return len(self.lines)

    def wait(self, pat, timeout, m):
        rx, end = re.compile(pat), time.time() + timeout
        while time.time() < end:
            with self.lock: seg = self.lines[m:]
            for t in seg:
                if rx.search(t): return t
            time.sleep(0.05)
        return None

    def send(self, c): self.s.write((c + "\n").encode())

    def status(self):
        m = self.mark(); self.send("status")
        t = self.wait(r'^\{"v":1,"type":"telemetry"', 3, m)
        return json.loads(t) if t else {}


def rec(item, ok, detail=""):
    results.append({"item": item, "result": "PASS" if ok else "FAIL", "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {item}  {detail}")


def faults(st): return st.get("charging", {}).get("faults", [])
def state(st): return st.get("charging", {}).get("state")


def main():
    e = Esp()
    m = e.mark(); e.s.rts = True; time.sleep(0.15); e.s.rts = False
    e.wait(r"\[meter\] I_house", 25, m); time.sleep(2)
    st = e.status()
    rec("P0 baseline: IDLE, no faults, V valid", state(st) == "IDLE" and not faults(st) and st["measurements"]["voltageV"],
        f"state={state(st)} faults={faults(st)} V={st.get('measurements', {}).get('voltageV')}")

    for name, scale in [("OV", 1.15), ("UV", 0.88)]:
        m = e.mark(); t0 = time.time(); e.send(f"meter test vscale {scale}")
        t = e.wait(r"Supply voltage .* outside", 6, m)
        dt = time.time() - t0
        st = e.status()
        rec(f"{name}1 x{scale}: VOLTAGE_OUT_OF_RANGE raised (debounced, {dt:.1f} s)",
            bool(t) and "VOLTAGE_OUT_OF_RANGE" in faults(st) and state(st) == "FAULT", f"{t} state={state(st)}")
        rec(f"{name}2 no SENSOR_FAULT for valid out-of-range data", "SENSOR_FAULT" not in faults(st), str(faults(st)))
        m = e.mark(); e.send("meter test off")
        t = e.wait(r"Fault cleared: VOLTAGE_OUT_OF_RANGE", 6, m)
        time.sleep(0.5); st = e.status()
        rec(f"{name}3 back in range: fault cleared, IDLE", bool(t) and state(st) == "IDLE" and not faults(st),
            f"state={state(st)} faults={faults(st)}")
        time.sleep(1)

    for name, ch, how in [("SFV", "v", "mid"), ("SFI", "i1", "clip")]:
        m = e.mark(); t0 = time.time(); e.send(f"meter test force {ch} {how}")
        t = e.wait(r"Sensor data implausible", 6, m)
        dt = time.time() - t0
        st = e.status()
        mm = st.get("measurements", {})
        rec(f"{name}1 force {ch} {how}: SENSOR_FAULT raised ({dt:.1f} s, >= 8 invalid windows)",
            bool(t) and "SENSOR_FAULT" in faults(st) and state(st) == "FAULT" and dt > 1.0, f"{t}")
        rec(f"{name}2 invalid data feeds no OV/OC fault", not any(f in faults(st) for f in ("VOLTAGE_OUT_OF_RANGE", "OVERCURRENT")),
            str(faults(st)))
        rec(f"{name}3 values not fabricated (V/I null)", mm.get("voltageV") is None and mm.get("currentA") is None,
            f"V={mm.get('voltageV')} I={mm.get('currentA')}")
        m = e.mark(); e.send("meter test off")
        t = e.wait(r"Fault cleared: SENSOR_FAULT", 6, m)
        time.sleep(0.8); st = e.status()
        rec(f"{name}4 valid again: SENSOR_FAULT cleared, IDLE", bool(t) and state(st) == "IDLE", f"state={state(st)} faults={faults(st)}")
        time.sleep(1)

    m = e.mark(); e.send("status")
    t = e.wait(r"\[stat\]", 12, m)
    rec("G1 GPIO12 never HIGH during the run", not e.high and bool(t) and "gpio12=0" in t, f"{len(e.high)} HIGH lines; {t}")
    e.run = False
    print(f"\n{sum(r['result'] == 'PASS' for r in results)}/{len(results)} PASS   {OUT}")
    json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
