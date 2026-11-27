"""Current-channel (SCT-013-100, GPIO34) calibration against a known load + clamp meter.

usage:
  python cal_current.py                     interactive; asks for the clamp-meter reading
  python cal_current.py --clamp 9.12        reading given on the command line (still asks to confirm)
  python cal_current.py --verify-only       compare only, never write a calibration
  python cal_current.py --channel i2        HOUSE CT on GPIO36 (only with HOUSE_CT_INSTALLED=1 firmware)

How the load must be connected
  A resistive load (e.g. a 2 kW heater, ~9 A) must flow through ONE conductor inside the
  SCT-013 clamp. With the default relay-OFF firmware the wallbox outlet is never energized,
  so feed the load from another socket and clamp the CT around its phase conductor (split
  lead / adapter), or use the DEMO build with the owner's approval. Clamp meter on the SAME
  conductor at the same time.

What it does
  1. reads `meter` 5x and the stored noise floor (`cal thr ?`); warns if the CT pin noise is
     above 4 mV RMS (calibration under noise reads high: sqrt(I^2 + noise^2));
  2. asks you for the clamp-meter reading (A RMS);
  3. shows the error of the current factor and the factor a reference calibration would set;
  4. ONLY after you type 'yes': sends `cal i1 ref <A>` (the firmware's guarded calibration
     refuses clipped / flat / off-centre / too-small signals) and re-reads `meter` 5x;
  5. saves everything to test_results/cal_current_<date>/.
Exit code: 0 within tolerance after the run, 1 outside, 2 aborted / no data.
"""
import argparse
import json
import statistics
import sys

import bench_common as bc

TOLERANCE_PCT = 5.0
NOMINAL_A_PER_V = 100.0  # SCT-013-100 "100A/1V"


CHANNEL_NAME = {"i1": "I_car", "i2": "I_house"}


def current_rows(text: str, channel: str = "i1") -> list[dict]:
    return [r for r in bc.parse_meter(text) if r["channel"] == CHANNEL_NAME[channel]]


def proposed_factor(ac_mv: list[float], clamp_a: float) -> float:
    """A per V RMS that maps the mean pin AC RMS to the clamp reading."""
    mv = statistics.mean(ac_mv)
    return clamp_a * 1000.0 / mv


def plausible_factor(f: float, nominal: float = NOMINAL_A_PER_V) -> bool:
    """Same plausibility window as the firmware's guarded `cal` (±50 % of nominal)."""
    return 0.5 * nominal <= f <= 1.5 * nominal


def noise_from_thr(text: str) -> float | None:
    """`[cal] thresholds: … measured noise V x mV, I y mV` -> y (mV) or None."""
    import re

    m = re.search(r"measured noise V\s+[\d.nan]+\s+mV,\s+I\s+([\d.]+|nan)\s+mV", text)
    if not m or m.group(1) == "nan":
        return None
    return float(m.group(1))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--clamp", type=float, help="clamp-meter reading, A RMS")
    ap.add_argument("--verify-only", action="store_true")
    ap.add_argument("--channel", choices=["i1", "i2"], default="i1", help="i1 = EV CT (GPIO34), i2 = house CT (GPIO36)")
    a = ap.parse_args()

    out = bc.results_dir("cal_current")
    port = bc.open_port()
    try:
        thr = bc.command("cal thr ?", 2, port)
        before = "".join(bc.command("meter", 2, port) for _ in range(5))
        rows = [r for r in current_rows(before, a.channel) if r["state"] in ("OK", "NO_LOAD", "BELOW_NOISE_FLOOR")]
        if len(rows) < 3:
            bc.say("NO DATA: current channel not valid (check the CT plug).")
            (out / "console.log").write_text(thr + before, encoding="utf-8")
            return 2
        noise = noise_from_thr(thr)
        if noise is not None and noise > 4.0:
            bc.say(f"WARNING: stored CT noise floor {noise:.1f} mV RMS > 4 mV: the calibration will read high "
                   "(noise adds in quadrature). Fix the wiring first if you can.")
        ac = [r["ac_mv"] for r in rows]
        shown = statistics.mean(r["value"] for r in rows)
        bc.say(f"pin AC {statistics.mean(ac):.2f} mV RMS (n={len(ac)}), shown {shown:.2f} A, factor {rows[-1]['factor']:.3f} ({rows[-1]['cal']})")
        clamp = a.clamp if a.clamp is not None else float(input("Clamp-meter reading on the same conductor (A RMS): "))
        if clamp < 2.0:
            bc.say("ABORT: use a load of at least 2 A (firmware guard: 20 mV at the pin).")
            return 2
        err = bc.pct_error(shown, clamp)
        f_new = proposed_factor(ac, clamp)
        bc.say(f"error before: {err:+.2f} %   proposed factor {f_new:.3f} A/V (nominal {NOMINAL_A_PER_V:.0f})")
        result = {"clamp_a": clamp, "shown_before_a": shown, "error_before_pct": err, "pin_ac_mv": ac,
                  "proposed_factor": f_new, "noise_floor_mv": noise}
        after = ""
        if not a.verify_only:
            if not plausible_factor(f_new):
                bc.say("ABORT: proposed factor outside 50-150 A/V - check the clamp position / reading.")
                return 2
            if input(f"Write `cal {a.channel} ref {clamp}` to the wallbox? type 'yes': ").strip().lower() == "yes":
                resp = bc.command(f"cal {a.channel} ref {clamp}", 3, port)
                bc.say(resp.strip().splitlines()[0] if resp.strip() else "(no response)")
                after = "".join(bc.command("meter", 2, port) for _ in range(5))
                rows_a = current_rows(after, a.channel)
                if rows_a:
                    shown_a = statistics.mean(r["value"] for r in rows_a)
                    result |= {"shown_after_a": shown_a, "error_after_pct": bc.pct_error(shown_a, clamp),
                               "cal_after": rows_a[-1]["cal"], "factor_after": rows_a[-1]["factor"], "response": resp}
                    bc.say(f"after: shown {shown_a:.2f} A, error {result['error_after_pct']:+.2f} %, {rows_a[-1]['cal']}")
            else:
                bc.say("not written")
    finally:
        port.close()
    (out / "console.log").write_text(thr + before + after, encoding="utf-8")
    (out / "result.json").write_text(json.dumps(result, indent=2), encoding="utf-8")
    final = result.get("error_after_pct", result["error_before_pct"])
    ok = abs(final) <= TOLERANCE_PCT
    bc.say(f"{'PASS' if ok else 'FAIL'}: {final:+.2f} % (tolerance ±{TOLERANCE_PCT} %)   saved: {out}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
