"""ZMPT101B (GPIO35) check against your multimeter reading at the socket.

usage:
  python zmpt_check.py                       asks for the multimeter reading
  python zmpt_check.py --dmm 228.4           reading on the command line
  python zmpt_check.py --recalibrate         after the check, OFFER `cal v ref <V>` (asks 'yes')

Mains must be ON at the box (box closed; the relay-OFF firmware never energizes the outlet).
Measure L-N at a socket on the same circuit at the same time.
The script reads `meter` 5x, requires the voltage channel state OK (grid present >= 150 V),
compares the mean with the multimeter, PASS within ±1 % (17 Nov calibration: 5/5 within ±1 %).
It never writes a calibration unless --recalibrate is given AND you type 'yes'.
Exit code: 0 PASS, 1 FAIL, 2 no data / aborted.
"""
import argparse
import json
import statistics
import sys

import bench_common as bc

TOLERANCE_PCT = 1.0


def voltage_rows(text: str) -> list[dict]:
    return [r for r in bc.parse_meter(text) if r["channel"] == "V"]


def check(rows: list[dict], dmm_v: float, tol: float = TOLERANCE_PCT) -> dict:
    ok_rows = [r for r in rows if r["state"] == "OK"]
    if len(ok_rows) < 3:
        return {"verdict": "NO_DATA", "reason": f"only {len(ok_rows)} windows with state OK (mains on?)"}
    v = statistics.mean(r["value"] for r in ok_rows)
    err = bc.pct_error(v, dmm_v)
    return {"verdict": "PASS" if abs(err) <= tol else "FAIL", "wallbox_v": v, "dmm_v": dmm_v, "error_pct": err,
            "spread_v": max(r["value"] for r in ok_rows) - min(r["value"] for r in ok_rows),
            "factor": ok_rows[-1]["factor"], "cal": ok_rows[-1]["cal"], "n": len(ok_rows), "tolerance_pct": tol}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dmm", type=float, help="multimeter reading, V RMS")
    ap.add_argument("--tolerance", type=float, default=TOLERANCE_PCT)
    ap.add_argument("--recalibrate", action="store_true")
    a = ap.parse_args()
    out = bc.results_dir("zmpt_check")
    port = bc.open_port()
    log = ""
    try:
        log = "".join(bc.command("meter", 2, port) for _ in range(5))
        rows = voltage_rows(log)
        dmm = a.dmm if a.dmm is not None else float(input("Multimeter L-N reading (V RMS): "))
        res = check(rows, dmm, a.tolerance)
        if res["verdict"] == "NO_DATA":
            bc.say(f"NO DATA: {res['reason']}")
            return 2
        bc.say(f"wallbox {res['wallbox_v']:.1f} V vs multimeter {dmm:.1f} V -> {res['error_pct']:+.2f} % "
               f"({res['verdict']}, tolerance ±{a.tolerance} %, factor {res['factor']} {res['cal']})")
        if a.recalibrate and input(f"Write `cal v ref {dmm}`? type 'yes': ").strip().lower() == "yes":
            resp = bc.command(f"cal v ref {dmm}", 3, port)
            after = "".join(bc.command("meter", 2, port) for _ in range(5))
            log += resp + after
            res["after"] = check(voltage_rows(after), dmm, a.tolerance)
            bc.say(f"after: {res['after'].get('wallbox_v', float('nan')):.1f} V ({res['after']['verdict']})")
    finally:
        port.close()
        (out / "console.log").write_text(log, encoding="utf-8")
    (out / "result.json").write_text(json.dumps(res, indent=2), encoding="utf-8")
    bc.say(f"saved: {out}")
    final = res.get("after", res)["verdict"]
    return 0 if final == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
