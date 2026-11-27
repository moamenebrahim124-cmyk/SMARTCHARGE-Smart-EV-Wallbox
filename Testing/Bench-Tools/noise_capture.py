"""One-command CT / ZMPT noise capture with PASS/FAIL (target: CT pin noise <= 4 mV RMS).

usage:
  python noise_capture.py                 30 s capture, limit 4 mV
  python noise_capture.py --seconds 60 --limit 4 --note "laptop on battery, after star ground"

Conditions (the script asks you to confirm them):
  - mains OFF at the box (otherwise the voltage floor is not captured),
  - NOTHING flowing through the CT (no load, coil OFF),
  - note whether the laptop runs on battery or on its charger.

What it does: reads `meter` 3x, runs the firmware's `cal noise <s>` capture,
parses the summary and writes everything to test_results/noise_<date>/ (log + summary.json).
It never changes thresholds (the firmware only stores the measured floors as diagnostics)
and never flashes or switches anything.
Exit code: 0 PASS, 1 FAIL, 2 no result.
"""
import argparse
import json
import sys

import bench_common as bc


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seconds", type=int, default=30)
    ap.add_argument("--limit", type=float, default=4.0, help="CT pin noise limit, mV RMS (default 4)")
    ap.add_argument("--note", default="", help="conditions, e.g. 'laptop on battery'")
    ap.add_argument("--yes", action="store_true", help="skip the confirmation prompt")
    a = ap.parse_args()

    if not a.yes:
        bc.say("Confirm: mains OFF at the box, nothing flowing through the CT, coil OFF. [y/N] ")
        if input().strip().lower() != "y":
            bc.say("aborted")
            return 2

    out = bc.results_dir("noise")
    port = bc.open_port()
    try:
        before = "".join(bc.command("meter", 2, port) for _ in range(3))
        cap = bc.command(f"cal noise {a.seconds}", a.seconds + 8, port)
        thr = bc.command("cal thr ?", 2, port)
    finally:
        port.close()
    log = before + cap + thr
    (out / "console.log").write_text(log, encoding="utf-8")

    noise = bc.parse_noise(cap)
    if not noise:
        bc.say(f"NO RESULT: no [noise] summary found (log: {out / 'console.log'})")
        return 2
    ok, verdict = bc.noise_verdict(noise, a.limit)
    summary = {"verdict": "PASS" if ok else "FAIL", "limit_mv": a.limit, "note": a.note, **noise,
               "meter_before": bc.parse_meter(before)}
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    bc.say(f"V pin {noise['v_mv']:.2f} mV RMS (= {noise['v_volts']:.1f} V; max {noise['v_max_mv']:.2f} mV)")
    bc.say(verdict)
    bc.say(f"saved: {out}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
