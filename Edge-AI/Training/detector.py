"""Python mirror of the complete on-device detector (src/anomaly/AnomalyDetector.cpp):
features -> rules -> ML score (K-means or autoencoder) -> class tree -> warn policy.

The C side reads the same exported parameters (models/anomaly_model_v1.json ->
AnomalyModel.h). tests/test_parity.py compares both on identical frames.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

import features as F
import rules as R

from common import CLASSES

CLASS_IDS = {c: k for k, c in enumerate(CLASSES)}
ML_CLASS_IDS = {0: "normal", 1: "current_fluctuation", 2: "voltage_sag_under_load", 3: "overcurrent_creep"}


def ml_inputs(feats: pd.DataFrame) -> np.ndarray:
    return feats[F.ML_FEATURES].to_numpy(dtype=np.float64)


def load_age(frames: pd.DataFrame, feats: pd.DataFrame) -> np.ndarray:
    """Consecutive under-load frames up to and including this one (per session)."""
    ul = feats["under_load"].to_numpy().astype(bool)
    sid = frames["session_id"].to_numpy() if "session_id" in frames else np.zeros(len(frames))
    age = np.zeros(len(ul), dtype=np.int32)
    run, prev = 0, None
    for k in range(len(ul)):
        if sid[k] != prev:
            run, prev = 0, sid[k]
        run = run + 1 if ul[k] else 0
        age[k] = run
    return age


TREND_AGE_S = 60   # itrend60 only once the whole 60 s window is under load (no ramp-up inside)


def compress(x: np.ndarray, s0) -> np.ndarray:
    """Signed log compression u = sign(x) * ln(1 + |x| / s0): keeps order, tames heavy tails."""
    return np.sign(x) * np.log1p(np.abs(x) / np.asarray(s0))


def ml_vector(feats: pd.DataFrame, age: np.ndarray) -> np.ndarray:
    x = ml_inputs(feats).copy()
    x[:, F.ML_FEATURES.index("itrend60")] *= (age >= TREND_AGE_S)
    return x


def standardize(x: np.ndarray, model: dict) -> np.ndarray:
    z = (compress(x, model["s0"]) - np.asarray(model["mean"])) / np.asarray(model["std"])
    return np.clip(z, -model["zclip"], model["zclip"])


def kmeans_score(z: np.ndarray, centroids: np.ndarray) -> np.ndarray:
    d = ((z[:, None, :] - centroids[None, :, :]) ** 2).sum(axis=2)
    return d.min(axis=1)


def ae_forward(z: np.ndarray, layers: list) -> np.ndarray:
    h = z
    for k, (w, b) in enumerate(layers):
        h = h @ np.asarray(w) + np.asarray(b)
        if k < len(layers) - 1:
            h = np.tanh(h)
    return h


def ae_score(z: np.ndarray, layers: list) -> np.ndarray:
    return ((ae_forward(z, layers) - z) ** 2).mean(axis=1)


def raw_score(z: np.ndarray, model: dict) -> np.ndarray:
    if model["kind"] == "kmeans":
        return kmeans_score(z, np.asarray(model["centroids"]))
    return ae_score(z, [(np.asarray(w), np.asarray(b)) for w, b in model["layers"]])


def tree_predict(z: np.ndarray, tree: dict) -> np.ndarray:
    feat, thr = np.asarray(tree["feature"]), np.asarray(tree["threshold"])
    left, right, cls = np.asarray(tree["left"]), np.asarray(tree["right"]), np.asarray(tree["cls"])
    out = np.zeros(len(z), dtype=np.int32)
    for r in range(len(z)):
        n = 0
        while left[n] >= 0:
            n = left[n] if z[r, feat[n]] <= thr[n] else right[n]
        out[r] = cls[n]
    return out


def run(frames: pd.DataFrame, model: dict, rule_cfg: R.RuleConfig | None = None) -> pd.DataFrame:
    feats = F.compute(frames)
    flags = R.run(frames, feats, rule_cfg)
    age = load_age(frames, feats)
    z = standardize(ml_vector(feats, age), model)
    gated = (feats["under_load"].to_numpy() == 1) & (age >= model["warmup_s"])
    score = np.where(gated, raw_score(z, model) / model["threshold"], 0.0)
    ml_anom = score >= 1.0
    cls = np.where(ml_anom, tree_predict(z, model["tree"]), 0)
    out = feats.copy()
    out["flags"] = flags
    out["score"] = score
    out["ml_anom"] = ml_anom.astype(np.int8)
    out["ml_class"] = cls
    # Final class, same precedence as AnomalyDetector.cpp: safety rules > ML (tree) > pattern rules.
    final = np.zeros(len(out), dtype=np.int32)
    for k in range(len(out)):
        f = int(flags[k])
        if f & R.SAFETY_FLAGS:
            final[k] = CLASS_IDS[R.baseline_class(f & R.SAFETY_FLAGS)]
        elif ml_anom[k] and cls[k]:
            final[k] = int(cls[k])
        elif f:
            final[k] = CLASS_IDS[R.baseline_class(f)]
        elif ml_anom[k]:
            final[k] = 1
    out["cls"] = final
    out["anomalous"] = (ml_anom | (flags != 0)).astype(np.int8)
    out["load_age"] = age
    return out


def alarms(anom: np.ndarray, session: np.ndarray, n_consec: int) -> np.ndarray:
    """1 at the frame where a run of anomalous frames reaches n_consec (one alarm per run)."""
    out = np.zeros(len(anom), dtype=np.int8)
    run, prev = 0, None
    for k in range(len(anom)):
        if session[k] != prev:
            run, prev = 0, session[k]
        run = run + 1 if anom[k] else 0
        if run == n_consec:
            out[k] = 1
    return out
