"""Phase C — labeled dataset builder (feature level, 1 s frames).

    python training/build_dataset.py [--seed N] [--scale 1.0]

Normal windows = PUBLIC-REAL house data (UCI, 1 min -> 1 s) + EV session shape
(ACN-Data when available, else SYNTHETIC CC-CV model, see ev_session_shape) +
the Run 1 Simulator's electrical model (V = source - (house + EV) * 0.09 ohm)
+ simulated SCT-013 / ZMPT101B sensor noise (SYNTHETIC, documented below).
Anomalies are SYNTHETIC episodes injected on top of those normal sessions.

Splits are by time AND by session: train draws UCI time from 2006-12-17 ..
2008-12-31, val from 2009, test from 2010; no UCI minute is used twice; every
session belongs to exactly one split.

Outputs (data/processed/): labeled_{train,val,test}.csv.gz + labeled_dataset.meta.json
"""
from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import (ADC_CHANNEL_SKEW_US, CHARGER_SETTINGS_A, CLASSES, GENERATOR_VERSION, HOUSE_LIMIT_A,  # noqa: E402
                    MAINS_HZ, PROCESSED, PROVENANCE_PUBLIC_UCI, PROVENANCE_SYNTHETIC, SEED,
                    SUPPLY_RESISTANCE_OHM, now_iso, read_meta, sha256)

SPLITS = {
    #        UCI time range                       clean, anomalous sessions
    "train": ("2006-12-17", "2008-12-31 23:59", 80, 40),
    "val":   ("2009-01-01", "2009-12-31 23:59", 25, 25),
    "test":  ("2010-01-01", "2010-11-25 23:59", 40, 30),
}

# ---- Sensor noise model (SYNTHETIC; per 1 s aggregate of 5 x 200 ms windows) ----
NOISE = {
    "ct_gain_sigma": 0.02,        # uncalibrated SCT-013 + burden tolerance, fixed per session
    "ct_noise_a": 0.04,           # 1 s Irms jitter (ADC noise after despike/median), A rms
    "ct_floor_a": 0.3,            # firmware cfg::kCtPersistA: below this the CT reads 0
    "zmpt_gain_sigma": 0.01,      # ZMPT101B ratio tolerance, fixed per session
    "zmpt_noise_v": 0.25,         # 1 s Vrms jitter, V rms
    "pf_skew_rad": 2 * np.pi * MAINS_HZ * ADC_CHANNEL_SKEW_US * 1e-6,  # sequential ADC V->I skew
}


@dataclass
class Session:
    sid: str
    split: str
    setting: float
    frames: pd.DataFrame
    episodes: list


def load_uci() -> pd.DataFrame:
    df = pd.read_csv(PROCESSED / "uci_clean_1min.csv.gz", parse_dates=["ts"]).set_index("ts")
    return df


def pick_window(uci: pd.DataFrame, rng, lo, hi, minutes: int, max_house: float, used: list):
    """Random contiguous valid UCI stretch inside [lo, hi] not overlapping earlier picks."""
    seg = uci.loc[lo:hi]
    valid = seg["valid"].to_numpy()
    house = seg["i_a"].to_numpy()
    for _ in range(4000):
        k = int(rng.integers(0, len(seg) - minutes - 1))
        if not valid[k:k + minutes].all():
            continue
        if np.nanmax(house[k:k + minutes]) > max_house:
            continue
        a, b = seg.index[k], seg.index[k + minutes - 1]
        if any(a <= ub and b >= ua for ua, ub in used):
            continue
        used.append((a, b))
        return seg.iloc[k:k + minutes]
    raise RuntimeError("no valid UCI window found")


def minute_to_seconds(x: np.ndarray, n_sec: int) -> np.ndarray:
    """1-minute averages -> 1 s by linear interpolation between minute centres
    (value of minute m placed at t = 60 m + 30 s)."""
    centers = np.arange(len(x)) * 60.0 + 30.0
    return np.interp(np.arange(n_sec, dtype=np.float64), centers, x)


def ev_session_shape(rng, n_charge: int, setting: float) -> np.ndarray:
    """SYNTHETIC EV current (ACN-Data blocked): ramp-up 2-6 s to k*setting
    (k 0.95-1.0: on-board charger draws slightly under the cable setting),
    regulation ripple, slow thermal drift, optional CC-CV taper at the end
    (full charge) and optional short car-side pause."""
    t = np.arange(n_charge, dtype=np.float64)
    level = setting * rng.uniform(0.95, 1.0)
    ramp = rng.uniform(2, 6)
    i = level * np.clip(t / ramp, 0, 1)
    i += 0.15 * np.sin(2 * np.pi * t / rng.uniform(600, 2400) + rng.uniform(0, 6.3))  # thermal drift
    i += rng.normal(0, 0.03, n_charge)                                                  # regulation ripple
    if rng.random() < 0.6:   # CC-CV taper over the last 10-40 min down to ~1 A, then the car stops
        tl = int(min(n_charge * 0.5, rng.uniform(600, 2400)))
        tau = tl / rng.uniform(2.5, 3.5)
        k0 = n_charge - tl
        i[k0:] = np.minimum(i[k0:], level * np.exp(-(t[k0:] - k0) / tau) + 0.03 * rng.normal(size=tl))
    if rng.random() < 0.1:   # car-side pause 1-5 min (scheduler), normal behaviour
        a = int(rng.uniform(0.2, 0.6) * n_charge)
        d = int(rng.uniform(60, 300))
        i[a:a + d] = 0.0
        ramp_back = np.clip(np.arange(min(6, n_charge - a - d)) / 4.0, 0, 1)
        i[a + d:a + d + len(ramp_back)] *= ramp_back
    return np.maximum(i, 0.0)


def build_session(uci, rng, split, idx, anomalous, used) -> Session:
    lo, hi, _, _ = SPLITS[split]
    setting = float(rng.choice(CHARGER_SETTINGS_A))
    pre, post = int(rng.uniform(180, 360)), int(rng.uniform(240, 480))
    n_charge = int(rng.uniform(0.5, 2.5) * 3600)
    n = pre + n_charge + post
    minutes = n // 60 + 2
    # Real load manager would pause above limit - setting - 4 A margin; keep normal sessions below it.
    win = pick_window(uci, rng, lo, hi, minutes, HOUSE_LIMIT_A - setting - 4.0, used)
    house = minute_to_seconds(win["i_a"].to_numpy(), n)
    v_uci = minute_to_seconds(win["v"].to_numpy(), n)
    p_kw = minute_to_seconds(win["p_kw"].to_numpy(), n)
    pf_house = np.clip(p_kw * 1000.0 / np.maximum(v_uci * house, 1.0), 0.3, 1.0)

    contactor = np.zeros(n, dtype=np.int8)
    contactor[pre:pre + n_charge] = 1
    i_ev = np.zeros(n)
    i_ev[pre:pre + n_charge] = ev_session_shape(rng, n_charge, setting)
    # Source voltage: real UCI voltage variation around its mean, re-centred on a
    # per-session nominal (Egyptian LV 220-230 V), damped to 0.8x.
    v_src = rng.uniform(222, 234) + 0.8 * (v_uci - v_uci.mean())
    pf_ev = rng.uniform(0.97, 0.995)

    sess = pd.DataFrame({
        "t": np.arange(n), "contactor": contactor, "i_ev_true": i_ev, "house_true": house,
        "v_src": v_src, "pf_ev": pf_ev, "pf_house": pf_house,
    })
    sess["uci_ts"] = (win.index[0] + pd.to_timedelta(sess["t"], unit="s")).astype(str)
    sess["label"] = "normal"
    sess["episode"] = -1
    sess["r_extra"] = 0.0
    sess["force"] = ""        # sensor-level overrides from injection
    sid = f"{split}-{idx:03d}"
    episodes = inject(sess, rng, setting, pre, n_charge) if anomalous else []
    frames = measure(sess, rng)
    frames.insert(0, "session_id", sid)
    frames.insert(1, "split", split)
    frames["setting_a"] = setting
    frames["prov_house"] = PROVENANCE_PUBLIC_UCI
    frames["prov_ev"] = PROVENANCE_SYNTHETIC   # ACN-Data blocked (no API token)
    frames["prov_anomaly"] = np.where(frames["label"] == "normal", "", PROVENANCE_SYNTHETIC)
    return Session(sid, split, setting, frames, episodes)


# ---------------- anomaly injection (SYNTHETIC) ----------------
def inject(s: pd.DataFrame, rng, setting, pre, n_charge) -> list:
    n = len(s)
    taken = np.zeros(n, dtype=bool)
    eps = []
    kinds = list(rng.choice(CLASSES[1:], size=int(rng.integers(2, 4)), replace=False))
    for e, kind in enumerate(map(str, kinds)):
        for _ in range(50):
            span = _place(kind, rng, n, pre, n_charge)
            if span is None:
                break
            a, b = span
            if not taken[max(0, a - 120):min(n, b + 120)].any():
                taken[a:b] = True
                _apply(kind, s, rng, a, b, setting)
                s.loc[a:b - 1, "label"] = kind
                s.loc[a:b - 1, "episode"] = e
                eps.append({"episode": e, "label": kind, "start": int(a), "end": int(b)})
                break
    return eps


def _place(kind, rng, n, pre, n_charge):
    c0, c1 = pre + 90, pre + n_charge - 60       # inside charging, after ramp
    if kind == "current_while_off":
        a = pre + n_charge + int(rng.uniform(5, 30))
        return a, min(n - 5, a + int(rng.uniform(10, 120)))
    dur = {"current_fluctuation": (30, 240), "voltage_sag_under_load": (120, 600),
           "overcurrent_creep": (0, 0), "implausible_values": (2, 20),
           "dropout_stale": (3, 60), "over_limit": (10, 120)}[kind]
    if kind == "voltage_sag_under_load" and rng.random() < 0.5:
        a = pre - 20                                  # loose contact present at switch-on
        return a, a + int(rng.uniform(*dur))
    if kind == "overcurrent_creep":
        d = 600
        if c1 - c0 < d + 10:
            return None
        a = int(rng.uniform(c0, c1 - d))
        return a, a + d                               # trimmed in _apply when 22 A is reached
    d = int(rng.uniform(*dur))
    if c1 - c0 < d + 10:
        return None
    a = int(rng.uniform(c0, c1 - d))
    return a, a + d


def _apply(kind, s, rng, a, b, setting):
    idx = slice(a, b)
    t = np.arange(b - a, dtype=np.float64)
    i0 = s["i_ev_true"].to_numpy()[a:b]
    if kind == "current_fluctuation":
        if rng.random() < 0.5:   # on/off cycling of the charger
            low = rng.uniform(0.0, 0.7)
            per = rng.uniform(4, 20)
            m = np.where((t % per) < per * rng.uniform(0.3, 0.7), 1.0, low)
        else:                    # unstable regulation: random level jumps every 1-3 s
            m = np.ones_like(t)
            k = 0
            while k < len(t):
                d = int(rng.uniform(1, 4))
                m[k:k + d] = rng.uniform(0.6, 1.05)
                k += d
        s.loc[a:b - 1, "i_ev_true"] = i0 * m
    elif kind == "voltage_sag_under_load":
        rx = rng.uniform(0.4, 1.5)
        wander = 1 + 0.3 * np.sin(2 * np.pi * t / rng.uniform(30, 120))
        dips = (rng.random(len(t)) < rng.uniform(0.05, 0.25)) * rng.uniform(2, 6, len(t)) / 16.0
        s.loc[a:b - 1, "r_extra"] = rx * wander + dips
    elif kind == "overcurrent_creep":
        rate = rng.uniform(0.3, 2.0) / 60.0               # A/s
        target = rng.uniform(21.6, 22.4)
        ramp = np.minimum(i0[0] + rate * t, target)
        end = int(np.argmax(ramp >= target)) if (ramp >= target).any() else len(t) - 1
        new_b = a + max(end, 30) + 1
        s.loc[a:new_b - 1, "i_ev_true"] = ramp[:new_b - a]
        s.loc[new_b:b - 1, "i_ev_true"] = target           # held until protector/operator
        s.loc[new_b:b - 1, "force"] = "hold"
    elif kind == "current_while_off":
        lvl = rng.uniform(1.0, setting)
        s.loc[a:b - 1, "i_ev_true"] = lvl + rng.normal(0, 0.05, b - a)   # contactor stays 0 (welded)
    elif kind == "implausible_values":
        s.loc[a:b - 1, "force"] = str(rng.choice(["v_zero", "v_high", "v_low", "nan", "saturated"]))
    elif kind == "dropout_stale":
        s.loc[a:b - 1, "force"] = str(rng.choice(["missing", "stale"]))
    elif kind == "over_limit":
        total = rng.uniform(41, 50)
        h = s["house_true"].to_numpy()[a:b]
        s.loc[a:b - 1, "house_true"] = np.maximum(h, total - i0)


# ---------------- measurement model ----------------
def measure(s: pd.DataFrame, rng) -> pd.DataFrame:
    n = len(s)
    i_ev = s["i_ev_true"].to_numpy()
    house = s["house_true"].to_numpy()
    main = house + i_ev                      # house main CT sees house + EV (as in firmware)
    v_true = s["v_src"].to_numpy() - main * SUPPLY_RESISTANCE_OHM - i_ev * s["r_extra"].to_numpy()
    g_ct, g_h, g_v = (1 + rng.normal(0, NOISE["ct_gain_sigma"]), 1 + rng.normal(0, NOISE["ct_gain_sigma"]),
                      1 + rng.normal(0, NOISE["zmpt_gain_sigma"]))
    v = v_true * g_v + rng.normal(0, NOISE["zmpt_noise_v"], n)
    i = i_ev * g_ct + rng.normal(0, NOISE["ct_noise_a"], n)
    ih = main * g_h + rng.normal(0, NOISE["ct_noise_a"], n)
    i = np.where(i < NOISE["ct_floor_a"], 0.0, i)
    ih = np.where(ih < NOISE["ct_floor_a"], 0.0, ih)
    phi = np.arccos(np.clip(s["pf_ev"].to_numpy(), -1, 1))
    pf_meas = np.cos(phi + NOISE["pf_skew_rad"])   # skew adds to the lagging angle (V sampled first)
    sv = v * i
    p = sv * pf_meas
    out = pd.DataFrame({"t": s["t"], "uci_ts": s["uci_ts"], "valid": 1, "contactor": s["contactor"],
                        "v": v, "i_ev": i, "i_house": ih, "p": p, "s": sv, "saturated": 0,
                        "label": s["label"], "episode": s["episode"]})
    f = s["force"].to_numpy()
    for k in np.flatnonzero(f != ""):
        kind = f[k]
        if kind == "v_zero":
            out.loc[k, ["v", "p", "s"]] = [rng.uniform(0, 3), 0.0, 0.0]
        elif kind == "v_high":
            out.loc[k, "v"] = rng.uniform(285, 300)
        elif kind == "v_low":
            out.loc[k, "v"] = rng.uniform(110, 145)
        elif kind == "nan":
            out.loc[k, ["v", "i_ev"]] = [np.nan, np.nan] if rng.random() < 0.5 else [out.loc[k, "v"], np.nan]
        elif kind == "saturated":
            out.loc[k, ["saturated", "i_ev"]] = [1, 70.7]
        elif kind == "missing":
            out.loc[k, ["valid", "v", "i_ev", "i_house", "p", "s"]] = [0, np.nan, np.nan, np.nan, np.nan, np.nan]
        elif kind == "stale":
            out.loc[k, ["v", "i_ev", "i_house", "p", "s"]] = out.loc[k - 1, ["v", "i_ev", "i_house", "p", "s"]].values
    return out


def build(seed: int = SEED, scale: float = 1.0, out_dir: Path = PROCESSED, uci: pd.DataFrame | None = None) -> dict:
    uci = load_uci() if uci is None else uci
    rng_master = np.random.default_rng(seed)
    meta_splits, out = {}, {}
    for split, (lo, hi, n_clean, n_anom) in SPLITS.items():
        rng = np.random.default_rng(rng_master.integers(0, 2**63))
        used: list = []
        n_clean, n_anom = max(2, int(n_clean * scale)), max(2, int(n_anom * scale))
        sessions = [build_session(uci, rng, split, k, k >= n_clean, used) for k in range(n_clean + n_anom)]
        df = pd.concat([s.frames for s in sessions], ignore_index=True)
        path = out_dir / f"labeled_{split}.csv.gz"
        df.to_csv(path, index=False, float_format="%.4f", compression={"method": "gzip", "mtime": 0})
        out[split] = df
        meta_splits[split] = {
            "file": path.name, "sha256": sha256(path), "uci_time_range": [lo, hi],
            "sessions": len(sessions), "clean_sessions": n_clean, "anomalous_sessions": n_anom,
            "frames": int(len(df)), "hours": round(len(df) / 3600, 2),
            "label_counts": {k: int(v) for k, v in df["label"].value_counts().items()},
            "episodes": [{"session": s.sid, **e} for s in sessions for e in s.episodes],
        }
    uci_meta = read_meta(PROCESSED / "uci_clean_1min.csv.gz")
    meta = {
        "generator_version": GENERATOR_VERSION, "seed": seed, "scale": scale, "created": now_iso(),
        "classes": CLASSES,
        "provenance": {
            "house_load_and_voltage_variation": f"{PROVENANCE_PUBLIC_UCI} ({uci_meta['citation']}; {uci_meta['license']})",
            "ev_session_shape": f"{PROVENANCE_SYNTHETIC} - ACN-Data blocked (API token required); CC-CV model in ev_session_shape()",
            "sensor_noise": f"{PROVENANCE_SYNTHETIC} - {NOISE}",
            "anomalies": f"{PROVENANCE_SYNTHETIC} - injected episodes, see inject()",
            "statement": "Normal behaviour is derived from public data measured on another household (UCI); "
                         "not from this project's sensors. Anomalies are synthetic.",
        },
        "transformations": [
            "UCI 1-min values -> 1 s by linear interpolation between minute centres",
            "house main current = UCI Global_intensity + EV current (firmware: house CT on the main = house + EV)",
            "source voltage = U(222,234) V + 0.8 x (UCI voltage - its session mean); "
            f"V = source - (house+EV) x {SUPPLY_RESISTANCE_OHM} ohm (Run 1 Simulator model) - EV x R_extra (sag anomaly)",
            "normal sessions only where UCI house current <= limit - setting - 4 A (load manager would not pause)",
            "measured PF = cos(acos(pf_true) + 2*pi*50*skew) with skew = ADC channel skew",
        ],
        "splits": meta_splits,
    }
    (out_dir / "labeled_dataset.meta.json").write_text(json.dumps(meta, indent=2, default=str))
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=SEED)
    ap.add_argument("--scale", type=float, default=1.0)
    a = ap.parse_args()
    res = build(a.seed, a.scale)
    for k, v in res.items():
        print(k, len(v), v["label"].value_counts().to_dict())
