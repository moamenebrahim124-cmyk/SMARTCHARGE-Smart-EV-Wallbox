"""Soak-test logger: V, I, P, kWh, PF, f, state, faults, coil output -> CSV + summary.

usage:
  python soak_logger.py                         30 min, a sample every 10 s
  python soak_logger.py --minutes 30 --interval 10 --note "2 kW heater, DEMO build"

Use it for the 30-min resistive-load soak (HARDWARE_TEST_PROCEDURE.md §D5) or an idle soak.
It only reads (`status` every interval). It never starts/stops charging, flashes or
switches anything. Ctrl+C ends early and still writes the summary.
Output: test_results/soak_<date>/soak.csv, summary.json, summary.md.
Exit code: 0 no faults and no invalid samples, 1 otherwise.
"""
import argparse
import csv
import json
import sys
import time
from datetime import datetime

import bench_common as bc

FIELDS = ["time", "uptime_s", "state", "contactor", "grid", "voltage_v", "current_a", "power_w", "energy_wh",
          "power_factor", "frequency_hz", "faults", "coil_out", "relay_block", "v_state", "i_state", "below_noise_floor"]


def row_from_telemetry(t: dict, when: str = "") -> dict:
    d, ch, m, s = t.get("device", {}), t.get("charging", {}), t.get("measurements", {}), t.get("sensors", {})
    det = s.get("detail", {})
    hw = d.get("hw", {})
    return {
        "time": when, "uptime_s": d.get("uptimeS"), "state": ch.get("state"), "contactor": ch.get("contactor"),
        "grid": t.get("power", {}).get("grid"), "voltage_v": m.get("voltageV"), "current_a": m.get("currentA"),
        "power_w": m.get("powerW"), "energy_wh": m.get("energyWh"), "power_factor": m.get("powerFactor"),
        "frequency_hz": m.get("frequencyHz"), "faults": "|".join(ch.get("faults", [])),
        "coil_out": hw.get("relayOutput"), "relay_block": hw.get("relayBlock"),
        "v_state": det.get("voltage", {}).get("state"), "i_state": det.get("current", {}).get("state"),
        "below_noise_floor": bool(m.get("currentBelowNoiseFloor", False)),
    }


def _stats(vals):
    v = [x for x in vals if isinstance(x, (int, float))]
    if not v:
        return None
    return {"min": min(v), "max": max(v), "mean": sum(v) / len(v), "n": len(v)}


def summarize(rows: list[dict]) -> dict:
    faults = sorted({f for r in rows for f in (r["faults"] or "").split("|") if f})
    states = {}
    for r in rows:
        states[r["state"]] = states.get(r["state"], 0) + 1
    e = [r["energy_wh"] for r in rows if isinstance(r["energy_wh"], (int, float))]
    invalid = sum(1 for r in rows if r["v_state"] not in ("OK", "NO_AC", None) or
                  r["i_state"] not in ("OK", "NO_LOAD", "BELOW_NOISE_FLOOR", None))
    return {
        "samples": len(rows), "states": states, "faults_seen": faults, "invalid_samples": invalid,
        "voltage_v": _stats(r["voltage_v"] for r in rows), "current_a": _stats(r["current_a"] for r in rows),
        "power_w": _stats(r["power_w"] for r in rows), "frequency_hz": _stats(r["frequency_hz"] for r in rows),
        "energy_kwh_delta": (max(e) - min(e)) / 1000.0 if len(e) >= 2 else None,
        "coil_on_samples": sum(1 for r in rows if r["coil_out"] == "ON"),
        "verdict": "PASS" if not faults and invalid == 0 and rows else "FAIL",
    }


def markdown(summary: dict, note: str) -> str:
    def s(k, unit):
        x = summary[k]
        return "—" if not x else f"{x['min']:.2f} / {x['mean']:.2f} / {x['max']:.2f} {unit} (n={x['n']})"
    return "\n".join([
        f"# Soak test — {datetime.now():%Y-%m-%d %H:%M}", "", f"Note: {note or '—'}", "",
        "| | min / mean / max |", "|---|---|",
        f"| Voltage | {s('voltage_v', 'V')} |", f"| Current | {s('current_a', 'A')} |",
        f"| Power | {s('power_w', 'W')} |", f"| Frequency | {s('frequency_hz', 'Hz')} |", "",
        f"Energy delivered: {summary['energy_kwh_delta'] if summary['energy_kwh_delta'] is not None else '—'} kWh",
        f"Samples: {summary['samples']} · states: {summary['states']} · coil ON samples: {summary['coil_on_samples']}",
        f"Faults seen: {', '.join(summary['faults_seen']) or 'none'} · invalid samples: {summary['invalid_samples']}",
        "", f"**Verdict: {summary['verdict']}**", ""])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--minutes", type=float, default=30)
    ap.add_argument("--interval", type=float, default=10)
    ap.add_argument("--note", default="")
    a = ap.parse_args()
    out = bc.results_dir("soak")
    rows = []
    port = bc.open_port()
    end = time.time() + a.minutes * 60
    try:
        with open(out / "soak.csv", "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=FIELDS)
            w.writeheader()
            while time.time() < end:
                t0 = time.time()
                tel = bc.parse_telemetry(bc.command("status", 2, port))
                if tel:
                    r = row_from_telemetry(tel, datetime.now().strftime("%H:%M:%S"))
                    rows.append(r)
                    w.writerow(r)
                    f.flush()
                    bc.say(f"{r['time']} {r['state']:<9} V={r['voltage_v']} I={r['current_a']} P={r['power_w']} "
                           f"E={r['energy_wh']} faults={r['faults'] or '-'} coil={r['coil_out']}")
                time.sleep(max(0.0, a.interval - (time.time() - t0)))
    except KeyboardInterrupt:
        bc.say("stopped early")
    finally:
        port.close()
    summary = summarize(rows)
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    (out / "summary.md").write_text(markdown(summary, a.note), encoding="utf-8")
    bc.say(markdown(summary, a.note))
    bc.say(f"saved: {out}")
    return 0 if summary["verdict"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
