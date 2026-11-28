"""Summarize the v1.8.0 `[ct]` serial lines (one every 10 s) from a noload_session.py log.

usage: python ct_idle_summary.py <session.log> [--since HH:MM:SS] [--until HH:MM:SS]
Prints count, mean and max of the broadband and the 50 Hz-filtered value (mV at the pin and A),
the shown value, the floor capture and the gate. Only lines with the coil OFF are idle data:
pass --since/--until to restrict to an idle period.
"""
import argparse
import re
import statistics as st
import sys

PAT = re.compile(
    r"^(\d\d:\d\d:\d\d)\.\d+ \[ct\] broadband ([\d.na-]+) mV = ([\d.na-]+) A \| filtered ([\d.na-]+) mV = ([\d.na-]+) A @ ([\d.na-]+) Hz"
    r" \| shown ([\d.na-]+) A(?: \(below floor\))? \| floor mean ([\d.na-]+) sigma ([\d.na-]+) max ([\d.na-]+) A \((.+?) #(\d+)\)"
    r" gate OFF ([\d.]+) ON ([\d.]+) A( CALIBRATION REQUIRED)?")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--since", default="00:00:00")
    ap.add_argument("--until", default="99:99:99")
    a = ap.parse_args()
    rows = []
    for line in open(a.log, encoding="utf-8", errors="replace"):
        m = PAT.match(line.strip())
        if m and a.since <= m.group(1) <= a.until:
            rows.append(m.groups())
    if not rows:
        print("no [ct] lines in range")
        return 1
    f = lambda i: [float(r[i]) for r in rows if r[i] not in ("nan", "-nan")]
    for name, mv, amp in (("broadband (raw)", 1, 2), ("filtered 50 Hz+h3-h7", 3, 4)):
        v_mv, v_a = f(mv), f(amp)
        print(f"{name:22s} n={len(v_a):3d}  mean {st.mean(v_mv):7.2f} mV = {st.mean(v_a):6.3f} A   max {max(v_mv):7.2f} mV = {max(v_a):6.3f} A")
    shown = f(6)
    last = rows[-1]
    print(f"shown value            max {max(shown):.2f} A ({sum(1 for s in shown if s == 0)} of {len(shown)} lines 0.00 A)")
    print(f"sync frequency         {min(f(5)):.2f}-{max(f(5)):.2f} Hz")
    print(f"last floor             mean {last[7]} sigma {last[8]} max {last[9]} A ({last[10]} #{last[11]}), gate OFF {last[12]} ON {last[13]} A"
          f"{' CALIBRATION REQUIRED' if last[14] else ''}")
    print(f"time range             {rows[0][0]} - {rows[-1][0]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
