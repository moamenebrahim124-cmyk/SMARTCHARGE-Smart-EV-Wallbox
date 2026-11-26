"""DEMO build: over-voltage and SENSOR_FAULT while CHARGING (meter test, not persisted), COM7.
usage: python demo_faults.py   (2 Owner card taps)"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_demo_faults_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results, lines, lock = [], [], threading.Lock()
s = serial.Serial(); s.port, s.baudrate, s.timeout = "COM7", 115200, 0.1
s.dtr = s.rts = False; s.open()


def rx():
    buf = b""
    while True:
        buf += s.read(4096)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            t = raw.decode("utf-8", "replace").rstrip("\r")
            LOG.write(f"{time.strftime('%H:%M:%S')} {t}\n"); LOG.flush()
            with lock: lines.append((time.time(), t))


threading.Thread(target=rx, daemon=True).start()
def mark():
    with lock: return len(lines)
def wait(pat, timeout, m):
    r, end = re.compile(pat), time.time() + timeout
    while time.time() < end:
        with lock: seg = lines[m:]
        for ts, t in seg:
            if r.search(t): return ts, t
        time.sleep(0.05)
    return None, None
def rec(item, ok, detail=""):
    results.append({"item": item, "result": "PASS" if ok else "FAIL", "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {item}  {detail}", flush=True)
def status():
    m = mark(); s.write(b"status\n")
    _, t = wait(r'^\{"v":1,"type":"telemetry"', 3, m)
    try: return json.loads(t) if t else {}
    except json.JSONDecodeError: return {}


def charge(n):
    print("\n" + "=" * 72 + "\n>>> Tap the OWNER card once (I will START over serial)\n" + "=" * 72, flush=True)
    m = mark()
    _, g = wait(r"\[ui\] screen ACCESS_GRANTED", 90, m)
    time.sleep(1.0)
    auth = status().get("charging", {}).get("authId")
    m = mark()
    s.write(("json " + json.dumps({"v": 1, "type": "cmd", "id": f"flt-{n}-{int(time.time())}", "cmd": "START_CHARGING", "args": {"authId": auth}}) + "\n").encode())
    _, on = wait(r"\[relay\] ON .*GPIO12=HIGH", 3, m)
    return bool(g and on)


print(f"log: {OUT}")
for n, (name, inject, expect) in enumerate([("Over-voltage x1.15", "meter test vscale 1.15", "VOLTAGE_OUT_OF_RANGE"),
                                            ("SENSOR_FAULT (V midpoint forced)", "meter test force v mid", "SENSOR_FAULT")]):
    if n: time.sleep(4)
    ok = charge(n)
    rec(f"{name}: setup CHARGING with relay ON", ok)
    if not ok: continue
    time.sleep(3)
    m = mark(); t0 = time.time(); s.write((inject + "\n").encode())
    ts_off, off = wait(r"\[relay\] (OFF|FORCED OFF)", 5, m)
    time.sleep(2.5)
    st = status()
    faults = st.get("charging", {}).get("faults", [])
    rec(f"{name}: relay OFF after {((ts_off or t0) - t0):.2f} s, fault {expect} raised", bool(off) and expect in faults,
        f"faults={faults} state={st.get('charging', {}).get('state')}")
    s.write(b"meter test off\n")
    _, clr = wait(rf"Fault cleared: {expect}", 10, m)
    time.sleep(1); st = status()
    rec(f"{name}: cleared after 'meter test off', back to IDLE, relay OFF", bool(clr) and st.get("charging", {}).get("state") == "IDLE",
        f"state={st.get('charging', {}).get('state')}")
print(f"\n{sum(r['result'] == 'PASS' for r in results)}/{len(results)} PASS   {OUT}")
json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)
