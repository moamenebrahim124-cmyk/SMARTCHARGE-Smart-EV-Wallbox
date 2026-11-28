"""v1.8.0 no-load test: one process owns COM7 for the whole session.

- Every serial line is appended to <log> with a host timestamp (ms).
- Commands written (one per line) to <log>.cmd are sent to the console and logged as ">> cmd".
- Never sends anything on its own: no relay command, no card. Opening the port does not reset
  the ESP32 (DTR/RTS held inactive) unless --reset is given.

usage: python noload_session.py <log> [--port COM7] [--reset] [--seconds N]
"""
import argparse
import os
import sys
import time

import serial


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--port", default="COM7")
    ap.add_argument("--reset", action="store_true")
    ap.add_argument("--seconds", type=float, default=7200)
    a = ap.parse_args()
    cmdf = a.log + ".cmd"
    open(cmdf, "a").close()
    pos = os.path.getsize(cmdf)
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = a.port, 115200, 0.05
    s.dtr = False
    s.rts = False
    s.open()
    if a.reset:
        s.rts = True
        time.sleep(0.15)
        s.rts = False
    t0 = time.time()
    buf = b""
    with open(a.log, "a", encoding="utf-8", errors="replace") as out:
        out.write(f"# session start {time.strftime('%Y-%m-%d %H:%M:%S')} port {a.port} reset={a.reset}\n")
        out.flush()
        while time.time() - t0 < a.seconds:
            buf += s.read(4096)
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                out.write(f"{time.strftime('%H:%M:%S')}.{int(time.time() * 1000) % 1000:03d} {line.decode('utf-8', 'replace').rstrip()}\n")
                out.flush()
            if os.path.getsize(cmdf) > pos:
                with open(cmdf, encoding="utf-8") as f:
                    f.seek(pos)
                    new = f.read()
                    pos = f.tell()
                for c in new.splitlines():
                    c = c.strip()
                    if c:
                        s.write((c + "\n").encode())
                        out.write(f"{time.strftime('%H:%M:%S')} >> {c}\n")
                        out.flush()
    s.close()


if __name__ == "__main__":
    sys.exit(main())
