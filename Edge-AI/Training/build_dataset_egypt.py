"""Run 4 Phase E — Egyptian labeled dataset (1 s frames), MODELED house + grid.

    python training/build_dataset_egypt.py [--seed N] [--scale 1.0]

Same session / anomaly / sensor model as build_dataset.py (Run 3), but:
  * house load = Egypt-adapted load model (egypt_load.py, Cairo weather), with
    non-inverter AC compressor starts (1 s inrush x3) and water-heater steps
  * grid = Egyptian LV behaviour (SIMULATED): per-session nominal U(214, 226) V,
    summer-evening sag of up to ~16 V (hot evenings 18:00-01:00, peak 21-23 h)
    so the box sees ~200-210 V under heavy load, slow wander and neighbourhood
    steps. Brownouts below 190 V (VA-Protector trip) are NOT normal and excluded.
  * EV sessions start mostly in the evening / night (when Egyptian owners charge)
  * no load-manager filter: the real box has no house sensor (Run 4 hardware
    correction), so house + EV can exceed 40 A in normal data.
Splits by Cairo weather year: train 2021-2022, val 2023, test 2024 (2025 unused).

Outputs: data/processed/egypt_{train,val,test}.csv.gz + egypt_dataset.meta.json
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_dataset as B  # noqa: E402
import egypt_load as EL  # noqa: E402
from common import CHARGER_SETTINGS_A, CLASSES, PROCESSED, PROVENANCE_SYNTHETIC, SEED, now_iso, sha256  # noqa: E402

GENERATOR_VERSION = "run4-egypt-dataset-1.0.0"
PROVENANCE_EGYPT_MODEL = "MODELED:EGYPT-LOAD-MODEL(Open-Meteo Cairo + UCI shape)"
SPLITS = {"train": ("2021-01-01", "2022-12-31", 70, 35),
          "val":   ("2023-01-01", "2023-12-31", 25, 20),
          "test":  ("2024-01-01", "2024-12-31", 40, 30)}
V_BASE = 220.0


def egypt_source_voltage(rng, ts: pd.DatetimeIndex, temp_c: np.ndarray, n: int) -> np.ndarray:
    """Per-second source voltage (SIMULATED Egyptian LV feeder)."""
    hour = ts.hour.to_numpy() + ts.minute.to_numpy() / 60.0
    evening = np.clip(1 - np.abs(((hour - 22.0 + 12) % 24) - 12) / 4.0, 0, 1)   # 18..02 h, peak 22 h
    heat = np.clip((temp_c - 26.0) / 10.0, 0, 1)
    sag = (4.0 + 12.0 * heat) * evening
    nominal = rng.uniform(214, 226)
    # slow wander (OU, tau 10 min, sigma 1.2 V) + neighbourhood steps every ~20 min
    w = np.zeros(n)
    a = np.exp(-1 / 600.0)
    e = rng.normal(0, 1.2 * np.sqrt(1 - a * a), n)
    for k in range(1, n):
        w[k] = a * w[k - 1] + e[k]
    steps = np.zeros(n)
    k = int(rng.integers(0, 1200))
    while k < n:
        steps[k:] += rng.normal(0, 1.5)
        k += int(rng.uniform(600, 2400))
    steps -= steps.mean()
    return np.maximum(nominal - sag + w + steps, 192.0)


def house_seconds(day_min: pd.DataFrame, rng, n: int, v_ref: float = V_BASE) -> np.ndarray:
    """1 s house current [A] from the minute model: base interpolated, AC/heater as steps, AC inrush."""
    base_a = day_min["base_kw"].to_numpy() * 1000 / (v_ref * EL.PF["base"])
    ac_a = day_min["ac_kw"].to_numpy() * 1000 / (v_ref * EL.PF["ac"])
    ht_a = day_min["heater_kw"].to_numpy() * 1000 / (v_ref * EL.PF["heater"])
    base = B.minute_to_seconds(base_a, n)
    m = np.minimum(np.arange(n) // 60, len(day_min) - 1)
    off = int(rng.integers(0, 60))                      # switching instant inside the minute
    m_sw = np.minimum(np.maximum((np.arange(n) - off) // 60, 0), len(day_min) - 1)
    ac = ac_a[m_sw]
    ht = ht_a[np.minimum(np.maximum((np.arange(n) - int(rng.integers(0, 60))) // 60, 0), len(day_min) - 1)]
    starts = np.flatnonzero(np.diff(np.concatenate([[0.0], ac])) > 1.0)
    for s in starts:                                    # compressor inrush, ~1 s at x3 of the step
        step = ac[s] - (ac[s - 1] if s > 0 else 0.0)
        ac[s] += 2.0 * step
    noise = 0.15 * rng.standard_normal(n)
    del m
    return np.maximum(base + ac + ht + noise, 0.2)


def pick_start(sim: pd.DataFrame, rng, lo, hi, minutes: int, used: list) -> int:
    ts = sim["ts"]
    idx = np.flatnonzero((ts >= lo).to_numpy() & (ts <= pd.Timestamp(hi) + pd.Timedelta(hours=23)).to_numpy())
    for _ in range(4000):
        k = int(rng.choice(idx[:-minutes - 2]))
        h = ts.iloc[k].hour
        # owners charge mostly in the evening / night: accept by hour weight
        wgt = 1.0 if (h >= 18 or h < 2) else (0.5 if h < 7 else 0.2)
        if rng.random() > wgt:
            continue
        a, b = k, k + minutes
        if any(a <= ub and b >= ua for ua, ub in used):
            continue
        used.append((a, b))
        return k
    raise RuntimeError("no Egyptian window found")


def build_session(sim, rng, split, idx, anomalous, used) -> B.Session:
    lo, hi, _, _ = SPLITS[split]
    setting = float(rng.choice(CHARGER_SETTINGS_A))
    pre, post = int(rng.uniform(180, 360)), int(rng.uniform(240, 480))
    n_charge = int(rng.uniform(0.5, 2.5) * 3600)
    n = pre + n_charge + post
    minutes = n // 60 + 2
    k = pick_start(sim, rng, lo, hi, minutes, used)
    win = sim.iloc[k:k + minutes]
    house = house_seconds(win, rng, n)
    ts = pd.DatetimeIndex(win["ts"].iloc[0] + pd.to_timedelta(np.arange(n), unit="s"))
    temp = B.minute_to_seconds(win["temp_c"].to_numpy(), n)
    contactor = np.zeros(n, dtype=np.int8)
    contactor[pre:pre + n_charge] = 1
    i_ev = np.zeros(n)
    i_ev[pre:pre + n_charge] = B.ev_session_shape(rng, n_charge, setting)
    sess = pd.DataFrame({"t": np.arange(n), "contactor": contactor, "i_ev_true": i_ev, "house_true": house,
                         "v_src": egypt_source_voltage(rng, ts, temp, n), "pf_ev": rng.uniform(0.97, 0.995),
                         "pf_house": 0.88})
    sess["uci_ts"] = ts.astype(str)
    sess["label"] = "normal"
    sess["episode"] = -1
    sess["r_extra"] = 0.0
    sess["force"] = ""
    sid = f"eg-{split}-{idx:03d}"
    episodes = B.inject(sess, rng, setting, pre, n_charge) if anomalous else []
    frames = B.measure(sess, rng)
    frames = frames.rename(columns={"uci_ts": "local_ts"})
    frames.insert(0, "session_id", sid)
    frames.insert(1, "split", split)
    frames["setting_a"] = setting
    frames["ramadan"] = int(win["ramadan"].iloc[0])
    frames["summer"] = int(ts[0].month in (6, 7, 8, 9))
    frames["evening"] = int(ts[0].hour >= 18 or ts[0].hour < 2)
    frames["prov_house"] = PROVENANCE_EGYPT_MODEL
    frames["prov_ev"] = PROVENANCE_SYNTHETIC
    frames["prov_anomaly"] = np.where(frames["label"] == "normal", "", PROVENANCE_SYNTHETIC)
    return B.Session(sid, split, setting, frames, episodes)


def build(seed: int = SEED + 4, scale: float = 1.0, out_dir: Path = PROCESSED, sim: pd.DataFrame | None = None) -> dict:
    sim = pd.read_csv(PROCESSED / "egypt_load_1min.csv.gz", parse_dates=["ts"]) if sim is None else sim
    rng_master = np.random.default_rng(seed)
    meta_splits, out = {}, {}
    for split, (lo, hi, n_clean, n_anom) in SPLITS.items():
        rng = np.random.default_rng(rng_master.integers(0, 2**63))
        used: list = []
        n_clean, n_anom = max(2, int(n_clean * scale)), max(2, int(n_anom * scale))
        sessions = [build_session(sim, rng, split, k, k >= n_clean, used) for k in range(n_clean + n_anom)]
        df = pd.concat([s.frames for s in sessions], ignore_index=True)
        path = out_dir / f"egypt_{split}.csv.gz"
        df.to_csv(path, index=False, float_format="%.4f", compression={"method": "gzip", "mtime": 0})
        out[split] = df
        nrm = df[df["label"] == "normal"]
        under = nrm[(nrm["contactor"] == 1) & (nrm["i_ev"] > 2)]
        meta_splits[split] = {
            "file": path.name, "sha256": sha256(path), "time_range": [lo, hi], "sessions": len(sessions),
            "clean_sessions": n_clean, "anomalous_sessions": n_anom, "frames": int(len(df)),
            "hours": round(len(df) / 3600, 2),
            "label_counts": {k: int(v) for k, v in df["label"].value_counts().items()},
            "normal_under_load_v": {"p01": float(under["v"].quantile(0.01)), "median": float(under["v"].median())},
            "sessions_summer_evening": int(df.groupby("session_id").first().eval("summer == 1 and evening == 1").sum()),
            "sessions_ramadan": int(df.groupby("session_id")["ramadan"].first().sum()),
            "max_house_main_a": float(df["i_house"].max()),
            "episodes": [{"session": s.sid, **e} for s in sessions for e in s.episodes],
        }
    meta = {"generator_version": GENERATOR_VERSION, "seed": seed, "scale": scale, "created": now_iso(),
            "classes": CLASSES,
            "provenance": {"house_load": PROVENANCE_EGYPT_MODEL + " - MODELED, not measured",
                           "grid": "SIMULATED Egyptian LV feeder (egypt_source_voltage)",
                           "ev_session_shape": PROVENANCE_SYNTHETIC + " (ACN-Data not available)",
                           "anomalies": PROVENANCE_SYNTHETIC},
            "splits": meta_splits}
    (out_dir / "egypt_dataset.meta.json").write_text(json.dumps(meta, indent=2, default=str))
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=SEED + 4)
    ap.add_argument("--scale", type=float, default=1.0)
    a = ap.parse_args()
    res = build(a.seed, a.scale)
    meta = json.loads((PROCESSED / "egypt_dataset.meta.json").read_text())
    for k, v in meta["splits"].items():
        print(k, v["sessions"], v["hours"], "h", v["normal_under_load_v"], "summer-eve", v["sessions_summer_evening"],
              "ramadan", v["sessions_ramadan"], "max main", round(v["max_house_main_a"], 1))
