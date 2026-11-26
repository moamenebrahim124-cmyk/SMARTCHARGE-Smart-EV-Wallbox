"""Read-only soak: polls `status` and records the FILTERED current the firmware
reports (measurements.currentA) plus the per-channel state.

usage: python soak_current.py <seconds> <out.csv>
Prints a summary: samples, how many non-zero, max, states seen. Sends only `status`.
"""
import csv
import json
import re
import sys
import time

import serial

PORT, BAUD = "COM7", 115200


def main() -> None:
    secs, out = float(sys.argv[1]), sys.argv[2]
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, BAUD, 0.05
    s.dtr = s.rts = False
    s.open()
    rows, buf, end = [], b"", time.time() + secs
    dec = json.JSONDecoder()
    while time.time() < end:
        s.write(b"status\n")
        t0 = time.time()
        while time.time() - t0 < 0.9:
            buf += s.read(8192)
        text = buf.decode("utf-8", "replace")
        buf = b""
        i = text.find('{"v":1,"type":"telemetry"')
        if i < 0:
            continue
        try:
            d, _ = dec.raw_decode(text[i:])
        except ValueError:
            m = re.search(r'"currentA":([0-9.]+|null)', text[i:])  # spliced log line: fall back
            st = re.search(r'"current":\{"state":"([A-Z_]+)"', text[i:])
            if not m:
                continue
            rows.append((round(time.time() - (end - secs), 1), m.group(1), st.group(1) if st else ""))
            continue
        cur = d.get("measurements", {}).get("currentA")
        state = d.get("sensors", {}).get("detail", {}).get("current", {}).get("state", "")
        rows.append((round(time.time() - (end - secs), 1), cur, state))
    s.close()
    with open(out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["t_s", "currentA", "state"])
        w.writerows(rows)
    vals = [float(r[1]) for r in rows if r[1] not in (None, "null")]
    nz = [v for v in vals if v > 0]
    print(f"samples {len(rows)}, numeric {len(vals)}, non-zero {len(nz)}, max {max(vals) if vals else 'n/a'}, "
          f"states {sorted(set(r[2] for r in rows))}")


if __name__ == "__main__":
    main()
