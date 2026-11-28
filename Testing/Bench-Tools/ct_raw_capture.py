"""Raw GPIO34 (CT) window capture + analysis: is the idle current reading a code bug or real pin noise?

usage:
  python ct_raw_capture.py --label usb_baseline                  serial (COM7), 20 windows
  python ct_raw_capture.py --label wifi_vin --http 192.168.4.1   over Wi-Fi (GET /api/v1/diag/raw)
  python ct_raw_capture.py --windows 40 --ch v                   ZMPT channel instead

Firmware >= 1.7.3 (`meter raw i` / `/api/v1/diag/raw`). Read-only: no thresholds, no relay, no flashing.
Each window is the exact sample set the firmware's pipeline used, plus the pipeline's own Irms for it,
so the host recomputation (independent code: numpy) is compared window by window.
Writes test_results/ctraw_<label>_<date>/ (windows.jsonl + summary.json).
"""
from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.request

import numpy as np

import bench_common as bc


def med5(x: np.ndarray) -> np.ndarray:
    p = np.pad(x, 2, mode="edge")
    return np.median(np.stack([p[k:k + len(x)] for k in range(5)]), axis=0)


def analyse(w: dict) -> dict:
    mv = np.asarray(w["mv"], dtype=float)
    t = np.asarray(w["tUs"], dtype=float) * 1e-6
    f = w["factor"]
    dt = np.diff(t)
    fs = 1.0 / np.median(dt)
    ac = mv - mv.mean()
    rms_raw = float(np.sqrt(np.mean(ac ** 2)))
    d = med5(mv)
    rms_desp = float(np.sqrt(np.mean((d - d.mean()) ** 2)))
    # Whole 50 Hz cycles only (independent check of the window length).
    span = t[-1] - t[0]
    ncyc = int(span * 50.0)
    m = t - t[0] < ncyc / 50.0
    dc = d[m]
    rms_whole = float(np.sqrt(np.mean((dc - dc.mean()) ** 2)))
    # Spectrum on a uniform resample (timestamps are real; Wi-Fi preemption adds jitter).
    tu = np.linspace(t[0], t[-1], len(t))
    u = np.interp(tu, t, mv)
    u -= u.mean()
    win = np.hanning(len(u))
    spec = np.abs(np.fft.rfft(u * win))
    freqs = np.fft.rfftfreq(len(u), d=(tu[1] - tu[0]))
    spec[0] = 0
    order = np.argsort(spec)[::-1]
    peaks = []
    for k in order:
        if all(abs(freqs[k] - p) > 15 for p, _ in peaks):
            peaks.append((float(freqs[k]), float(spec[k])))
        if len(peaks) == 3:
            break
    # Share of AC power in the 50 Hz family (45-55, 95-105, 145-155 Hz ...) vs broadband.
    p2 = spec ** 2
    mains = np.zeros_like(p2, dtype=bool)
    for h in range(1, 11):
        mains |= (freqs > 50 * h - 5) & (freqs < 50 * h + 5)
    share50 = float(p2[mains].sum() / p2.sum()) if p2.sum() > 0 else float("nan")
    return {
        "window": w["window"], "n": len(mv), "fs_hz": round(fs, 1), "span_ms": round(span * 1e3, 2),
        "max_gap_us": int(dt.max() * 1e6), "mean_mv": round(float(mv.mean()), 1),
        "min_mv": int(mv.min()), "max_mv": int(mv.max()), "p2p_mv": int(mv.max() - mv.min()),
        "acrms_raw_mv": round(rms_raw, 2), "acrms_despiked_mv": round(rms_desp, 2),
        "acrms_whole_cycles_mv": round(rms_whole, 2), "whole_cycles": ncyc,
        "host_amps": round(rms_desp / 1000 * f, 3),
        "fw_irms_calc_a": w["irmsCalcA"], "fw_current_a": w["currentA"], "factor": f, "cal": w["cal"],
        "fw_vs_host_pct": round((w["irmsCalcA"] - rms_desp / 1000 * f) / (rms_desp / 1000 * f) * 100, 3)
        if rms_desp > 0 else None,
        "peaks_hz": [round(p, 1) for p, _ in peaks], "mains_family_power_share": round(share50, 3),
    }


def grab_serial(port, ch: str) -> dict | None:
    out = bc.command(f"meter raw {'i' if ch == 'i' else 'vw'}", 4, port)
    for line in out.splitlines():
        if line.startswith("[rawjson] {"):
            try:
                w = json.loads(line[len("[rawjson] "):])
            except json.JSONDecodeError:
                return None  # serial line corrupted (byte drop / interleaved log): skip, take the next window
            return w if len(w.get("mv", [])) == w.get("n") == len(w.get("tUs", [])) else None
    return None


def grab_http(host: str, ch: str) -> dict | None:
    try:
        with urllib.request.urlopen(f"http://{host}/api/v1/diag/raw?ch={ch}", timeout=5) as r:
            return json.loads(r.read().decode())
    except (OSError, ValueError):
        return None  # Wi-Fi hiccup / timeout / truncated body: skip, try the next window


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--label", required=True)
    ap.add_argument("--windows", type=int, default=20)
    ap.add_argument("--ch", choices=["i", "v"], default="i")
    ap.add_argument("--http", help="device IP: read over Wi-Fi instead of USB serial")
    ap.add_argument("--note", default="")
    a = ap.parse_args()

    out = bc.results_dir(f"ctraw_{a.label}")
    rows, seen = [], set()
    port = None if a.http else bc.open_port()
    status = ""
    try:
        if port:
            status = bc.command("status", 3, port)
        tries = 0
        while len(rows) < a.windows and tries < a.windows * 4:
            tries += 1
            w = grab_http(a.http, a.ch) if a.http else grab_serial(port, a.ch)
            if not w or w["window"] in seen:
                time.sleep(0.25)
                continue
            seen.add(w["window"])
            rows.append((w, analyse(w)))
            time.sleep(0.3)
    finally:
        if port:
            port.close()
    if not rows:
        bc.say("NO RESULT: no raw windows (firmware >= 1.7.3?)")
        return 2
    with open(out / "windows.jsonl", "w", encoding="utf-8") as fh:
        for w, r in rows:
            fh.write(json.dumps({"raw": w, "analysis": r}) + "\n")
    A = [r for _, r in rows]

    def stat(k):
        v = np.array([r[k] for r in A], dtype=float)
        return {"median": round(float(np.median(v)), 2), "min": round(float(v.min()), 2), "max": round(float(v.max()), 2)}

    from collections import Counter
    top = Counter(r["peaks_hz"][0] for r in A).most_common(3)
    summary = {
        "label": a.label, "note": a.note, "channel": a.ch, "transport": "http" if a.http else "serial",
        "windows": len(A), "factor": A[0]["factor"], "cal": A[0]["cal"],
        **{k: stat(k) for k in ["mean_mv", "min_mv", "max_mv", "p2p_mv", "acrms_raw_mv", "acrms_despiked_mv",
                                "acrms_whole_cycles_mv", "host_amps", "fw_irms_calc_a", "fw_vs_host_pct",
                                "mains_family_power_share", "fs_hz", "max_gap_us"]},
        "dominant_hz_top": top,
        "status_line": [l for l in status.splitlines() if "gpio12" in l or "coil out" in l],
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    s = summary
    bc.say(f"[{a.label}] {s['windows']} windows, factor {s['factor']} ({s['cal']}), fs {s['fs_hz']['median']} Hz")
    bc.say(f"  mean {s['mean_mv']['median']} mV  min {s['min_mv']['min']}  max {s['max_mv']['max']}  "
           f"p2p {s['p2p_mv']['median']} mV")
    bc.say(f"  AC RMS raw {s['acrms_raw_mv']['median']} mV | despiked {s['acrms_despiked_mv']['median']} mV "
           f"(range {s['acrms_despiked_mv']['min']}-{s['acrms_despiked_mv']['max']}) | whole cycles "
           f"{s['acrms_whole_cycles_mv']['median']} mV")
    bc.say(f"  host amps {s['host_amps']['median']} A vs firmware Irms {s['fw_irms_calc_a']['median']} A "
           f"(diff {s['fw_vs_host_pct']['min']}..{s['fw_vs_host_pct']['max']} %)")
    bc.say(f"  dominant frequency (per-window top peak): {top}; 50 Hz-family power share "
           f"{s['mains_family_power_share']['median']}")
    bc.say(f"saved: {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
