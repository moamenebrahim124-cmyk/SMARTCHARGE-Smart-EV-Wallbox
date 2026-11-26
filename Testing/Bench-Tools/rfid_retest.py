"""Focused physical re-test: authorized card + hold-on-reader (card ..E8:06 already enrolled)."""
import datetime as dt
import json
import os
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "test_results",
                   dt.datetime.now().strftime("rfid_retest_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "esp32_serial.log"), "w", encoding="utf-8")
T0 = time.time()
lines = []
s = serial.Serial()
s.port, s.baudrate, s.timeout = (sys.argv[1] if len(sys.argv) > 1 else "COM7"), 115200, 0.2
s.dtr = False
s.rts = False
s.open()


def pump():
    buf = b""
    while True:
        buf += s.read(4096)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            l = raw.decode("utf-8", "replace").rstrip("\r")
            lines.append((time.time(), l))
            LOG.write(f"[{time.time() - T0:7.1f}s] {l}\n")
            LOG.flush()


threading.Thread(target=pump, daemon=True).start()


def send(c):
    t = time.time()
    s.write((c + "\n").encode())
    return t


def wait(pred, since, timeout):
    end = time.time() + timeout
    while time.time() < end:
        for t, l in list(lines):
            if t >= since and pred(l):
                return l
        time.sleep(0.05)
    return None


def status():
    for _ in range(4):
        t = send("status")
        l = wait(lambda x: x.startswith("{") and '"telemetry"' in x, t, 2)
        if l:
            try:
                return json.loads(l)
            except ValueError:
                pass
    return None


def cmd(c):
    t = send('json {"v":1,"type":"cmd","id":"r","cmd":"%s"}' % c)
    l = wait(lambda x: x.startswith('{"v":1,"type":"ack"'), t, 3)
    return json.loads(l) if l else None


results = []


def rec(step, actual, ok):
    results.append({"step": step, "actual": actual, "result": "PASS" if ok else "FAIL"})
    print(f"\n   -> {'PASS' if ok else 'FAIL'}: {actual}\n", flush=True)


time.sleep(1)
cmd("CANCEL_AUTHORIZATION")
cmd("REQUEST_AUTHORIZATION")
print("=" * 64 + "\n STEP A - AUTHORIZED CARD\n Tap the ENROLLED card (the one used before), then take it away.\n (waiting up to 3 minutes)\n" + "=" * 64, flush=True)
t = time.time()
acc = wait(lambda l: "RFID_ACCEPTED" in l or "RFID_DENIED" in l, t, 180)
time.sleep(0.8)
st = status()
opens = []
for _ in range(10):
    x = status()
    opens.append(bool(x) and x["charging"]["contactor"] == "OPEN")
    time.sleep(1)
rec("A Authorized card", f"{acc}; state={st and st['charging']['state']} rfid={st and st['charging']['rfid']}; contactor OPEN {sum(opens)}/10",
    bool(acc and "RFID_ACCEPTED" in acc and st and st["charging"]["state"] == "READY" and all(opens)))
wait(lambda l: "[rfid] card removed" in l, t, 30)
cmd("CANCEL_AUTHORIZATION")

print("=" * 64 + "\n STEP B - HOLD\n Put the card on the reader and LEAVE IT THERE, count slowly to 5,\n then take it away. (waiting up to 3 minutes)\n" + "=" * 64, flush=True)
t = time.time()
first = wait(lambda l: "[rfid] card detected" in l, t, 180)
t1 = time.time()
rem = first and wait(lambda l: "[rfid] card removed" in l, t1, 60)
tr = next((tt for tt, l in lines if tt >= t1 and "[rfid] card removed" in l), time.time())
present = tr - t1 - 1.0  # removal is reported after 1 s of absence
det = sum(1 for tt, l in lines if tt >= t and "[rfid] card detected" in l)
rec("B Card held on reader", f"on reader ~{present:.1f} s, detections={det}, removed={'yes' if rem else 'no'}",
    bool(first and rem and det == 1 and present >= 3.0))

resets = [l for t_, l in lines if "lost its configuration" in l or "stopped responding" in l]
rec("C Reader stability during retest", f"{len(resets)} reset/fault events: {resets[:3]}", len(resets) == 0)
json.dump(results, open(os.path.join(OUT, "results.json"), "w", encoding="utf-8"), indent=2, ensure_ascii=False)
n = sum(r["result"] == "PASS" for r in results)
print("=" * 64 + f"\n DONE: {n}/{len(results)} passed. Results: {os.path.abspath(OUT)}\n You can close this window.\n" + "=" * 64)
