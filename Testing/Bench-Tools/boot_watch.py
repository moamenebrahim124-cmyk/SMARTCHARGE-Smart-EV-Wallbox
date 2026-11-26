"""Boot-robustness watcher for relay_test (BOOT_TEST=1 build).

usage: python boot_watch.py [expected_boots=7] [timeout_s=900]

Keeps COM7 open without resetting the ESP32; when the port disappears (USB
power cycle) it reconnects automatically. Every boot prints one RESULT line;
ROM lines (rst:/boot:/invalid header) are recorded when the ROM log is on.
Writes boot_watch.log next to this script.
"""
import os
import re
import sys
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PORT = "COM7"
want = int(sys.argv[1]) if len(sys.argv) > 1 else 7
timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 900
LOG = os.path.join(os.path.dirname(os.path.abspath(__file__)), "boot_watch.log")

boots, rom, bad, port_drops = [], [], [], 0
t0 = time.time()
cur = {}


def emit(line):
    stamp = f"[{time.time() - t0:7.1f}s] {line}"
    print(stamp, flush=True)
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(stamp + "\n")


def handle(line):
    global cur
    if line.startswith(("rst:", "ets ")) or "boot:0x" in line:
        rom.append(line)
        emit("ROM  " + line)
    if "invalid header" in line or "flash read err" in line or "Guru Meditation" in line:
        bad.append(line)
        emit("BAD  " + line)
    m = re.match(r"BOOT #(\d+) since power-on, reset reason: (.+)", line)
    if m:
        cur = {"n": int(m.group(1)), "reason": m.group(2).strip()}
    if line.startswith("strap reg"):
        cur["strap"] = line
    if "RESULT" in line:
        cur["result"] = line.split("RESULT", 1)[1].strip()
        ok = "strap=OK" in line and "LOW(OFF)" in line
        cur["ok"] = ok
        boots.append(cur)
        emit(f"BOOT {len(boots)}/{want}: #{cur.get('n')} reason={cur.get('reason')} {cur.get('result')} "
             f"-> {'OK' if ok else 'FAIL'}")
        cur = {}
    if "RELAY ON" in line:
        bad.append(line)
        emit("BAD  relay switched ON in boot-test mode: " + line)


open(LOG, "w").close()
emit(f"watching {PORT}: waiting for {want} boots (press EN 5x, power-cycle 2x)")
while len(boots) < want and time.time() - t0 < timeout:
    try:
        s = serial.Serial()
        s.port, s.baudrate, s.timeout = PORT, 115200, 0.2
        s.dtr = s.rts = False
        s.open()
        buf = b""
        while len(boots) < want and time.time() - t0 < timeout:
            buf += s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                handle(raw.decode("utf-8", "replace").strip())
        s.close()
    except Exception as ex:
        port_drops += 1
        emit(f"port unavailable ({type(ex).__name__}) - waiting for USB to come back")
        while time.time() - t0 < timeout:
            time.sleep(0.5)
            try:
                serial.Serial(PORT).close()
                emit("port back")
                break
            except Exception:
                pass

ok = [b for b in boots if b.get("ok")]
emit("=" * 60)
emit(f"boots seen: {len(boots)} (wanted {want}); OK: {len(ok)}; bad lines: {len(bad)}; port drops: {port_drops}")
for b in boots:
    emit(f"  #{b.get('n')} {b.get('reason'):<14} {b.get('result')}")
emit(f"ROM lines: {rom or 'none (ROM log silenced: GPIO15 low at reset)'}")
emit("RESULT: " + ("PASS" if len(boots) >= want and len(ok) == len(boots) and not bad else "FAIL"))
