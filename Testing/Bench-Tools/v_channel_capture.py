"""Voltage-channel (ZMPT101B, GPIO35) capture without mains: N `meter` windows + telemetry.

usage: python v_channel_capture.py --label "charger" [--windows 12]
Prints per-window pin mean/min/max/AC RMS (bias removed per window), computed volts,
state, and the firmware's frequency (from telemetry); saves test_results/vcap_<label>_<date>/.
Read-only: never changes thresholds, never flashes, never switches anything.
If the firmware supports `meter raw` (fw >= 1.7.1) it also saves one raw window and
reports the dominant frequency from an FFT of that window.
"""
import argparse
import json
import math
import statistics
import sys

import bench_common as bc


def dominant_frequency(samples_mv: list[float], dt_us: float) -> tuple[float, float]:
    """(frequency Hz, share of AC power) of the strongest DFT bin, 5 Hz .. 2 kHz."""
    n = len(samples_mv)
    m = sum(samples_mv) / n
    x = [s - m for s in samples_mv]
    total = sum(v * v for v in x) or 1e-12
    fs = 1e6 / dt_us
    best = (0.0, 0.0)
    for k in range(1, n // 2):
        f = k * fs / n
        if f < 5 or f > 2000:
            continue
        re = sum(v * math.cos(2 * math.pi * k * i / n) for i, v in enumerate(x))
        im = sum(v * math.sin(2 * math.pi * k * i / n) for i, v in enumerate(x))
        p = 2 * (re * re + im * im) / n  # power of this bin (two-sided -> one-sided)
        if p > best[1]:
            best = (f, p)
    return best[0], best[1] / total


def parse_raw(text: str) -> tuple[list[float], float] | None:
    """`[raw] v dtUs=<x> n=<n>` followed by comma-separated mV values."""
    for line in text.splitlines():
        if line.startswith("[raw] v "):
            head, _, vals = line.partition(":")
            dt = float(head.split("dtUs=")[1].split()[0])
            return [float(v) for v in vals.split(",") if v.strip()], dt
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True, help="e.g. charger | battery")
    ap.add_argument("--windows", type=int, default=12)
    a = ap.parse_args()
    out = bc.results_dir(f"vcap_{a.label}")
    port = bc.open_port()
    try:
        log = "".join(bc.command("meter", 1.5, port) for _ in range(a.windows))
        freqs = []
        for _ in range(3):
            t = bc.parse_telemetry(bc.command("status", 3, port))
            if t:
                freqs.append(t["measurements"].get("frequencyHz"))
        raw = bc.command("meter raw", 4, port)
    finally:
        port.close()
    rows = [r for r in bc.parse_meter(log) if r["channel"] == "V"]
    (out / "console.log").write_text(log + raw, encoding="utf-8")
    if not rows:
        bc.say("NO DATA")
        return 2
    s = {
        "label": a.label, "windows": len(rows),
        "mean_mv": statistics.mean(r["mean_mv"] for r in rows),
        "min_mv": min(r["min_mv"] for r in rows), "max_mv": max(r["max_mv"] for r in rows),
        "ac_rms_mv_mean": statistics.mean(r["ac_mv"] for r in rows),
        "ac_rms_mv_max": max(r["ac_mv"] for r in rows),
        "volts_shown_mean": statistics.mean(r["value"] for r in rows),
        "volts_shown_max": max(r["value"] for r in rows),
        "states": {st: sum(1 for r in rows if r["state"] == st) for st in {r["state"] for r in rows}},
        "factor": rows[-1]["factor"], "fw_frequency_hz": freqs,
    }
    rw = parse_raw(raw)
    if rw:
        f, share = dominant_frequency(*rw)
        s |= {"raw_samples": len(rw[0]), "dominant_hz": round(f, 1), "dominant_share": round(share, 3)}
    (out / "summary.json").write_text(json.dumps(s, indent=2), encoding="utf-8")
    bc.say(json.dumps(s, indent=2))
    bc.say(f"saved: {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
