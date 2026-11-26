"""Phase D — feature extraction, Python mirror of firmware src/anomaly/AnomalyFeatures.cpp.

THE definition lives in C (AnomalyFeatures.cpp). This file must compute the same
numbers on the same 1 s frames; tests/test_parity.py runs both on identical
input and checks |py - c| <= 1e-3 + 1e-4 * |py| (C uses float32 storage).

Input: one row per second ("frame"):
  valid      1 = a fresh, plausible measurement arrived for this second
  contactor  1 = contactor commanded ON
  v          Vrms [V]            (1 s aggregate of five 200 ms metering windows)
  i_ev       Irms EV CT [A]
  i_house    Irms house-main CT [A] (house + EV, as the firmware load manager)
  p          active power EV channel [W]
  s          apparent power EV channel [VA]
  saturated  1 = ADC clipping reported by the channel

Per-frame features: v, i_ev, i_house, p, s, pf (= p/s if s > 1 else 0), contactor.
Rolling (over the last 10 frames, valid ones only, need >= 5):
  std_i10, range_i10, vstd10,
  slope_vi10 = cov(v, i_ev) / var(i_ev) if var(i_ev) >= 1 A^2 else 0   [V/A]
  rstd_i10   = std of i_ev after removing its least-squares linear trend over
               time (a smooth CC-CV taper leaves ~0, cycling does not)   [A]
Rolling 60 frames (valid and i_ev > 2 A, need >= 30):
  itrend60 = least-squares slope of i_ev over time [A/min]
ready10 / ready60 = 1 when the minimum counts are met.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

W10 = 10
MIN10 = 5
W60 = 60
MIN60 = 30
LOAD_A = 2.0
SLOPE_MIN_VAR = 1.0

ML_FEATURES = ["rstd_i10", "slope_vi10", "vstd10", "itrend60"]


def _rolling_valid(x: np.ndarray, ok: np.ndarray, w: int):
    """Returns (n, sum, sumsq) over the last w frames counting only ok frames."""
    xv = np.where(ok, x, 0.0)
    c = np.concatenate([[0.0], np.cumsum(ok.astype(np.float64))])
    s = np.concatenate([[0.0], np.cumsum(xv)])
    q = np.concatenate([[0.0], np.cumsum(xv * xv)])
    idx = np.arange(1, len(x) + 1)
    lo = np.maximum(0, idx - w)
    return c[idx] - c[lo], s[idx] - s[lo], q[idx] - q[lo]


def _rolling_minmax(x: np.ndarray, ok: np.ndarray, w: int):
    n = len(x)
    hi = np.full(n, -np.inf)
    lo = np.full(n, np.inf)
    xa = np.where(ok, x, np.nan)
    for k in range(min(w, n)):            # sessions shorter than the window
        sh = np.full(n, np.nan)
        sh[k:] = xa[: n - k] if k else xa
        hi = np.fmax(hi, sh)
        lo = np.fmin(lo, sh)
    return hi, lo


def compute(frames: pd.DataFrame, session_col: str | None = "session_id") -> pd.DataFrame:
    """Features for every frame. Rolling windows restart at each session."""
    if session_col and session_col in frames.columns:
        parts = [compute_one(g) for _, g in frames.groupby(session_col, sort=False)]
        return pd.concat(parts)
    return compute_one(frames)


def compute_one(f: pd.DataFrame) -> pd.DataFrame:
    valid = f["valid"].to_numpy().astype(bool)
    v = f["v"].to_numpy(dtype=np.float64)
    i = f["i_ev"].to_numpy(dtype=np.float64)
    finite = np.isfinite(v) & np.isfinite(i)
    ok = valid & finite
    v0 = np.where(ok, v, 0.0)
    i0 = np.where(ok, i, 0.0)

    n10, si, qi = _rolling_valid(i0, ok, W10)
    _, sv, qv = _rolling_valid(v0, ok, W10)
    _, svi, _ = _rolling_valid(v0 * i0, ok, W10)
    ready10 = n10 >= MIN10
    nn = np.maximum(n10, 1)
    mi, mv = si / nn, sv / nn
    var_i = np.maximum(qi / nn - mi * mi, 0.0)
    var_v = np.maximum(qv / nn - mv * mv, 0.0)
    cov = svi / nn - mi * mv
    tt = np.arange(len(f), dtype=np.float64)
    _, st10, qt10 = _rolling_valid(tt, ok, W10)
    _, sti10, _ = _rolling_valid(tt * i0, ok, W10)
    var_t = np.maximum(qt10 / nn - (st10 / nn) ** 2, 0.0)
    cov_ti = sti10 / nn - (st10 / nn) * mi
    resid = np.maximum(var_i - np.where(var_t > 1e-9, cov_ti * cov_ti / np.where(var_t > 1e-9, var_t, 1.0), 0.0), 0.0)
    hi, lo = _rolling_minmax(i, ok, W10)
    out = pd.DataFrame(index=f.index)
    out["std_i10"] = np.where(ready10, np.sqrt(var_i), 0.0)
    out["range_i10"] = np.where(ready10, hi - lo, 0.0)
    out["rstd_i10"] = np.where(ready10, np.sqrt(resid), 0.0)
    out["vstd10"] = np.where(ready10, np.sqrt(var_v), 0.0)
    out["slope_vi10"] = np.where(ready10 & (var_i >= SLOPE_MIN_VAR), cov / np.maximum(var_i, 1e-12), 0.0)

    # 60 s trend on loaded frames; t = frame index (1 frame = 1 s).
    load = ok & (i > LOAD_A)
    t = np.arange(len(f), dtype=np.float64)
    n60, st, qt = _rolling_valid(t, load, W60)
    _, sy, _ = _rolling_valid(i0, load, W60)
    _, sty, _ = _rolling_valid(t * i0, load, W60)
    ready60 = n60 >= MIN60
    m = np.maximum(n60, 1)
    den = qt / m - (st / m) ** 2
    num = sty / m - (st / m) * (sy / m)
    out["itrend60"] = np.where(ready60 & (den > 1e-9), num / np.where(den > 1e-9, den, 1.0) * 60.0, 0.0)

    s_ = f["s"].to_numpy(dtype=np.float64)
    p_ = f["p"].to_numpy(dtype=np.float64)
    out["pf"] = np.where(ok & np.isfinite(s_) & (s_ > 1.0), p_ / np.where(s_ > 1.0, s_, 1.0), 0.0)
    out["ready10"] = ready10.astype(np.int8)
    out["ready60"] = ready60.astype(np.int8)
    out["under_load"] = (ok & (f["contactor"].to_numpy() == 1) & (i > LOAD_A) & ready10).astype(np.int8)
    return out
