"""Guided PHYSICAL test: ESP32 + real MFRC522 + real card(s).  RFID only — no relay, no mains.

Run with the MFRC522 firmware build flashed and the reader wired (see docs/RFID_MFRC522.md):
    python rfid_physical_test.py [COM7]
Results are written to ../test_results/rfid_physical_<time>/ (log + results.json).
UIDs are only ever shown masked (last 2 bytes).
"""
from __future__ import annotations

import datetime as dt
import json
import msvcrt
import os
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PORT = sys.argv[1] if len(sys.argv) > 1 else "COM7"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "test_results",
                   dt.datetime.now().strftime("rfid_physical_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "esp32_serial.log"), "w", encoding="utf-8")
T0 = time.time()

lines: list[tuple[float, str]] = []
results: list[dict] = []

s = serial.Serial()
s.port, s.baudrate, s.timeout = PORT, 115200, 0.2
s.dtr = False
s.rts = False
s.open()


def pump() -> None:
    buf = b""
    while True:
        buf += s.read(4096)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            line = raw.decode("utf-8", "replace").rstrip("\r")
            lines.append((time.time(), line))
            LOG.write(f"[{time.time() - T0:7.1f}s] {line}\n")
            LOG.flush()


threading.Thread(target=pump, daemon=True).start()


def send(cmd: str) -> float:
    t = time.time()
    s.write((cmd + "\n").encode())
    return t


def wait_line(pred, since: float, timeout: float, skippable: bool = False):
    """Wait for a serial line matching pred after `since`. Enter skips if allowed."""
    end = time.time() + timeout
    seen = 0
    while time.time() < end:
        for i in range(seen, len(lines)):
            t, l = lines[i]
            if t >= since and pred(l):
                return l
        seen = len(lines)
        if skippable and msvcrt.kbhit() and msvcrt.getwch() in "\r\n":
            return "SKIPPED"
        time.sleep(0.05)
    return None


def status() -> dict | None:
    for _ in range(4):
        t = send("status")
        l = wait_line(lambda x: x.startswith("{") and '"telemetry"' in x, t, 2.0)
        if l:
            try:
                return json.loads(l)
            except ValueError:
                pass
    return None


def protocol(cmd: str) -> dict | None:
    t = send('json {"v":1,"type":"cmd","id":"p","cmd":"%s"}' % cmd)
    l = wait_line(lambda x: x.startswith('{"v":1,"type":"ack"'), t, 3.0)
    return json.loads(l) if l else None


def record(step: str, expected: str, actual: str, passed: bool | None) -> None:
    res = "SKIPPED" if passed is None else ("PASS" if passed else "FAIL")
    results.append({"step": step, "expected": expected, "actual": actual, "result": res})
    print(f"\n   → {res}: {actual}\n")


def banner(title: str, text: str) -> None:
    print("\n" + "=" * 68 + f"\n {title}\n" + "=" * 68 + f"\n {text}\n", flush=True)


def contactor_open() -> bool:
    st = status()
    return bool(st) and st["charging"]["contactor"] == "OPEN"


# ───────────────────────── Test sequence ─────────────────────────
print(__doc__)
time.sleep(1.0)
st = status()
reader_ok = bool(st) and "RFID_READER" not in st["charging"]["faults"] and st["device"].get("hw", {}).get("rfid") == "MFRC522"
t = send("card list")
rd = wait_line(lambda l: l.startswith("reader:"), t, 2.0)
record("0 Reader self-check", "MFRC522 firmware, reader answering over SPI, no RFID_READER fault",
       f"{rd}; faults={st and st['charging']['faults']}; rfid backend={st and st['device'].get('hw', {}).get('rfid')}", reader_ok)
if not reader_ok:
    print("Reader not ready - stopping. Run `rfid diag` in a serial monitor and see docs/RFID_MFRC522.md.")
    sys.exit(1)

send("card clear")
protocol("CANCEL_AUTHORIZATION")
time.sleep(0.5)

# 1) Unknown card → DENIED
protocol("REQUEST_AUTHORIZATION")
banner("STEP 1/5 - UNKNOWN CARD", "Tap your RFID card on the reader briefly, then take it away.\n (waiting up to 3 minutes...)")
t = time.time()
det = wait_line(lambda l: "[rfid] card detected" in l, t, 180)
den = det and wait_line(lambda l: "RFID_DENIED" in l, t, 5)
st = status()
start = protocol("START_CHARGING")
record("1 Unknown card", "card detected, UID read, authentication DENIED, START refused, contactor OPEN",
       f"{det}; {den}; rfid={st and st['charging']['rfid']}; START -> {start and start.get('reason')}; "
       f"contactor={st and st['charging']['contactor']}",
       bool(det and den and st and st["charging"]["rfid"] == "DENIED" and start and start.get("reason") == "NOT_AUTHORIZED"
            and st["charging"]["contactor"] == "OPEN"))
wait_line(lambda l: "[rfid] card removed" in l, t, 30)

# 2) Card held on the reader → exactly one event
banner("STEP 2/5 - HOLD THE CARD", "Place the card on the reader and KEEP it there for about 5 seconds,\n then remove it. (waiting up to 3 minutes...)")
t = time.time()
first = wait_line(lambda l: "[rfid] card detected" in l, t, 180)
held_from = time.time()
removed = first and wait_line(lambda l: "[rfid] card removed" in l, held_from, 60)
held = time.time() - held_from
detections = sum(1 for (tt, l) in lines if tt >= t and "[rfid] card detected" in l)
record("2 Repeated-read suppression", "one detection while the card stays on the reader; removal detected",
       f"held ~{held:.1f} s, detections={detections}, removal={'yes' if removed else 'no'}",
       bool(first and removed and detections == 1 and held >= 2.0))

# 3) Enroll the card (authorization list)
t = send("card add Owner")
banner("STEP 3/5 - ENROLL", "Tap the SAME card again to add it to the authorized list as \"Owner\".\n (waiting up to 3 minutes...)")
enr = wait_line(lambda l: "enrolled for Owner" in l or "not enrolled" in l, t, 180)
st = status()
t2 = send("card list")
lst = wait_line(lambda l: "Owner" in l and l.strip().startswith("["), t2, 2.0)
record("3 Enrollment", "card added to directory (masked in logs), enrollment does not authenticate",
       f"{enr}; list: {lst}; rfid={st and st['charging']['rfid']}",
       bool(enr and "enrolled for Owner" in enr and lst and st and st["charging"]["rfid"] != "AUTHENTICATED"))
wait_line(lambda l: "[rfid] card removed" in l, t, 30)
time.sleep(4.5)  # let a previous DENIED indication expire

# 4) Authorized card → AUTHENTICATED, contactor stays OPEN
protocol("CANCEL_AUTHORIZATION")
protocol("REQUEST_AUTHORIZATION")
banner("STEP 4/5 - AUTHORIZED CARD", "Tap the SAME (now enrolled) card again.\n (waiting up to 3 minutes...)")
t = time.time()
acc = wait_line(lambda l: "RFID_ACCEPTED" in l, t, 180)
time.sleep(0.8)
st = status()
opens = []
for _ in range(10):  # watch the contactor for 10 s — no START is ever sent in this test
    opens.append(contactor_open())
    time.sleep(1.0)
record("4 Authorized card", "AUTHENTICATED -> READY; contactor/relay never activated (stays OPEN for 10 s)",
       f"{acc}; state={st and st['charging']['state']} rfid={st and st['charging']['rfid']}; contactor OPEN in {sum(opens)}/10 checks",
       bool(acc and st and st["charging"]["state"] == "READY" and st["charging"]["rfid"] == "AUTHENTICATED" and all(opens)))
wait_line(lambda l: "[rfid] card removed" in l, t, 30)
protocol("CANCEL_AUTHORIZATION")

# 5) Optional second (unknown) card
protocol("REQUEST_AUTHORIZATION")
banner("STEP 5/5 - SECOND CARD (optional)", "If you have ANOTHER card/tag, tap it now (it is not enrolled).\n Otherwise press ENTER in this window to skip. (waits up to 2 minutes)")
t = time.time()
det2 = wait_line(lambda l: "[rfid] card detected" in l, t, 120, skippable=True)
if det2 in (None, "SKIPPED"):
    record("5 Second unknown card", "a different card is DENIED", "skipped (no second card)", None)
else:
    den2 = wait_line(lambda l: "RFID_DENIED" in l or "RFID_ACCEPTED" in l, t, 5)
    record("5 Second unknown card", "a different card is DENIED", f"{det2}; {den2}", bool(den2 and "RFID_DENIED" in den2))
protocol("CANCEL_AUTHORIZATION")

st = status()
record("6 Safety", "contactor OPEN, no charging session at end of test",
       f"state={st and st['charging']['state']} contactor={st and st['charging']['contactor']} session={st and st.get('session')}",
       bool(st and st["charging"]["contactor"] == "OPEN" and not st.get("session")))

with open(os.path.join(OUT, "results.json"), "w", encoding="utf-8") as f:
    json.dump(results, f, indent=2, ensure_ascii=False)
n_pass = sum(r["result"] == "PASS" for r in results)
n_fail = sum(r["result"] == "FAIL" for r in results)
banner("DONE", f"{n_pass} passed, {n_fail} failed, {len(results) - n_pass - n_fail} skipped.\n Results: {os.path.abspath(OUT)}\n"
       " The enrolled card stays authorized (serial `card clear` removes it).\n You can close this window.")
