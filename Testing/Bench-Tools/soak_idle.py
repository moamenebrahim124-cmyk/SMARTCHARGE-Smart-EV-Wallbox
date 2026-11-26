"""Read-only idle soak: alternately sends `status` (FILTERED current the firmware
reports, measurements.currentA + state) and `meter` (one raw window: CT pin AC RMS
in mV and the unfiltered current). Sends nothing else. DTR/RTS held low (no reset).

usage: python soak_idle.py <seconds> <out_prefix>
writes <out_prefix>_status.csv and <out_prefix>_meter.csv and prints a summary.
"""
import csv
import json
import re
import statistics
import sys
import time

import serial

PORT, BAUD = "COM7", 115200
METER_I = re.compile(r"\[meter\] I_car\s+GPIO34\s+\S+\s+state (\S+)\s+min\s+(\d+) max\s+(\d+) mean\s+([\d.]+) mV\s+ac\s+([\d.]+) mV rms ->\s+([\d.]+) A")


def read_for(s, secs):
    buf, t0 = b"", time.time()
    while time.time() - t0 < secs:
        buf += s.read(8192)
    return buf.decode("utf-8", "replace")


def main() -> None:
    secs, prefix = float(sys.argv[1]), sys.argv[2]
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, BAUD, 0.05
    s.dtr = s.rts = False
    s.open()
    dec = json.JSONDecoder()
    st_rows, m_rows = [], []
    start = time.time()
    while time.time() - start < secs:
        t = round(time.time() - start, 1)
        s.write(b"status\n")
        text = read_for(s, 0.6)
        i = text.find('{"v":1,"type":"telemetry"')
        if i >= 0:
            try:
                d, _ = dec.raw_decode(text[i:])
                st_rows.append((t, d.get("measurements", {}).get("currentA"),
                                d.get("sensors", {}).get("detail", {}).get("current", {}).get("state", "")))
            except ValueError:
                m = re.search(r'"currentA":([0-9.]+|null)', text[i:])
                if m:
                    st_rows.append((t, m.group(1), ""))
        s.write(b"meter\n")
        text = read_for(s, 0.6)
        for m in METER_I.finditer(text):
            m_rows.append((round(time.time() - start, 1), m.group(1), m.group(5), m.group(6)))
    s.close()
    with open(prefix + "_status.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["t_s", "currentA_filtered", "state"]); w.writerows(st_rows)
    with open(prefix + "_meter.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["t_s", "state", "pin_ac_mV_rms", "window_A"]); w.writerows(m_rows)

    fv = [float(r[1]) for r in st_rows if r[1] not in (None, "null")]
    above = [v for v in fv if v > 1.0]
    nz = [v for v in fv if v > 0]
    mv = [float(r[2]) for r in m_rows]
    wa = [float(r[3]) for r in m_rows]
    print(f"status samples {len(st_rows)} numeric {len(fv)}; >1.0 A {len(above)} "
          f"({100*len(above)/max(1,len(fv)):.2f} %); non-zero {len(nz)}; max {max(fv) if fv else 'n/a'}; "
          f"states {sorted(set(r[2] for r in st_rows))}")
    print(f"meter windows {len(m_rows)}; pin noise mV rms min {min(mv):.2f} avg {statistics.mean(mv):.2f} "
          f"max {max(mv):.2f}; raw window A >1.0: {sum(1 for a in wa if a > 1.0)} "
          f"({100*sum(1 for a in wa if a > 1.0)/max(1,len(wa)):.2f} %), max {max(wa):.2f} A" if mv else "meter windows 0")
    print("times >1.0 A (filtered):", [r[0] for r in st_rows if r[1] not in (None, "null") and float(r[1]) > 1.0])


if __name__ == "__main__":
    main()
