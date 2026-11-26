"""Focused DEMO retest: app START/STOP (local) + card STOP, COM7.

No questions while a session is running (the 60 s demo auto-stop must not
interfere). usage: python demo_retest.py
"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_demo_retest_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results = []
lines, lock = [], threading.Lock()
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


def prompt(t): print("\n" + "=" * 72 + f"\n>>> {t}\n" + "=" * 72, flush=True)


def ask(q):
    while True:
        a = input(f"\n>>> {q} [y/n]: ").strip().lower()
        if a in ("y", "n"): return a == "y"


def status():
    m = mark(); s.write(b"status\n")
    _, t = wait(r'^\{"v":1,"type":"telemetry"', 3, m)
    try: return json.loads(t) if t else {}
    except json.JSONDecodeError: return {}


print(f"log: {OUT}")
# 0 — app connected locally?
m = mark()
_, st = wait(r"\[stat\].* ws=[1-9]", 25, m)
rec("A0 App connected locally (WebSocket client on the board)", bool(st), (st or "no client in 25 s")[:120])

# 1 — app START / STOP
prompt("Tap the OWNER card, then press START in the app. After ~10 s press STOP in the app.")
m = mark()
_, gr = wait(r"\[ui\] screen ACCESS_GRANTED", 90, m)
_, on = wait(r"\[relay\] ON .*GPIO12=HIGH", 90, m)
_, st_ = wait(r"CHARGING_STARTED", 5, m)
_, stop = wait(r"Charging stopped from the app", 70, m) if on else (None, None)
_, off = wait(r"\[relay\] OFF", 3, m) if stop else (None, None)
rec("A1 Card granted, START from the app -> relay ON", bool(gr and on), f"{on}")
rec("A2 STOP from the app -> relay OFF", bool(stop and off), f"{stop}")

# 2 — card STOP (session started from the app; no questions while it runs)
time.sleep(3)
prompt("Tap the OWNER card, press START in the app, then within 20 s tap the SAME card again to STOP.")
m = mark()
ts_on, on = wait(r"\[relay\] ON .*GPIO12=HIGH", 120, m)
ts_stop, stop = wait(r"Charging stopped by card", 40, m) if on else (None, None)
_, off = wait(r"\[relay\] OFF", 3, m) if stop else (None, None)
dur = (ts_stop - ts_on) if (ts_on and ts_stop) else -1
rec(f"C1 Card tap STOP -> relay OFF ({dur:.1f} s after START, before the 60 s auto-stop)", bool(on and stop and off) and dur < 59, f"{stop}")

# 3 — confirmations (no session running now)
st = status()
rec("Q1 Clicks heard on app START/STOP and card STOP", ask("Did you hear relay click + contactor clunk on each START and STOP?"))
rec("Q2 App 1.2.0 live data", ask("App (Settings shows 1.2.0): live V / Hz / current 'A*', energy and cost, no demo banner, START/STOP worked?"))
rec("Q3 TFT after card STOP", ask("TFT showed COMPLETED / 'Stopped - tap card to charge again' after the card STOP?"))
print(f"\n{sum(r['result'] == 'PASS' for r in results)}/{len(results)} PASS   {OUT}")
json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)
