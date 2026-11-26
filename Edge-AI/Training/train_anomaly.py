"""Phase F1 — train and select the on-device anomaly detector.

    python training/train_anomaly.py

Unsupervised on `normal` only (train split, clean sessions, under-load frames):
  * K-means distance (k = 4, 8, 16)
  * tiny autoencoder 5-8-3-8-5 (numpy, tanh, Adam)
Supervised class hint: depth-limited decision tree on the labeled train frames
(normal + ML classes), used only to name the class of an ML alarm.

Threshold: smallest score threshold whose ALARMS (N consecutive anomalous
frames, one alarm per run) on held-out validation normal data stay below
TARGET_FP_PER_10H. Selection: highest validation episode detection among the
candidates meeting the FP target and the size budget (<= 50 KB flash, <= 20 KB RAM).
Test split is used once, for the final report.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd
from sklearn.cluster import KMeans
from sklearn.tree import DecisionTreeClassifier

sys.path.insert(0, str(Path(__file__).resolve().parent))
import detector as D  # noqa: E402
import features as F  # noqa: E402
import rules as R  # noqa: E402
from common import CLASSES, ML_CLASSES, MODELS, PROCESSED, REPORTS, SEED, now_iso, read_meta, sha256  # noqa: E402

MODEL_VERSION = "anomaly-v1.0.0"
N_CONSEC = 5            # warn after N consecutive anomalous 1 s windows
WARMUP_S = 12           # ML not scored in the first seconds of a load period (ramp-up)
TARGET_FP_PER_10H = 0.5  # selection target, half of the requirement (<= 1 alarm / 10 h)
ZCLIP = 20.0
GRACE_S = 10            # an alarm up to 10 s after an episode still counts as detected


def load(split: str) -> pd.DataFrame:
    return pd.read_csv(PROCESSED / f"labeled_{split}.csv.gz", low_memory=False, dtype={"prov_anomaly": str})


def prepare(split: str):
    fr = load(split)
    fe = F.compute(fr)
    fe["flags"] = R.run(fr, fe)
    fe["age"] = D.load_age(fr, fe)
    return fr, fe


GUARD_AFTER_S = 60      # rolling windows still contain an episode this long after it ends


def normal_mask(fr: pd.DataFrame) -> np.ndarray:
    """Normal frames not within [episode start - 10 s, episode end + 60 s] (window lag)."""
    lab = (fr["label"].to_numpy() != "normal").astype(np.int8)
    sid = fr["session_id"].to_numpy()
    near = np.zeros(len(fr), dtype=bool)
    for idx in fr.groupby("session_id").indices.values():
        a = lab[idx]
        if not a.any():
            continue
        c = np.concatenate([[0], np.cumsum(a)])
        n = len(a)
        k = np.arange(n)
        hi = np.minimum(n, k + 11)
        lo = np.maximum(0, k - GUARD_AFTER_S)
        near[idx] = (c[hi] - c[lo]) > 0
    return (lab == 0) & ~near


def is_clean(fr: pd.DataFrame) -> np.ndarray:
    bad = fr.groupby("session_id")["label"].transform(lambda s: (s != "normal").any())
    return ~bad.to_numpy()


# ---------------- models ----------------
def train_kmeans(z: np.ndarray, k: int) -> dict:
    km = KMeans(n_clusters=k, n_init=10, random_state=SEED).fit(z)
    return {"kind": "kmeans", "k": k, "centroids": km.cluster_centers_.tolist()}


def train_autoencoder(z: np.ndarray, hidden=(8, 3, 8), epochs=25, lr=3e-3, batch=512) -> dict:
    rng = np.random.default_rng(SEED)
    sizes = [z.shape[1], *hidden, z.shape[1]]
    W = [rng.normal(0, np.sqrt(1.0 / a), (a, b)) for a, b in zip(sizes[:-1], sizes[1:])]
    B = [np.zeros(b) for b in sizes[1:]]
    mW = [np.zeros_like(w) for w in W]; vW = [np.zeros_like(w) for w in W]
    mB = [np.zeros_like(b) for b in B]; vB = [np.zeros_like(b) for b in B]
    t = 0
    for _ in range(epochs):
        perm = rng.permutation(len(z))
        for s in range(0, len(z), batch):
            x = z[perm[s:s + batch]]
            hs = [x]
            for k in range(len(W)):
                h = hs[-1] @ W[k] + B[k]
                hs.append(np.tanh(h) if k < len(W) - 1 else h)
            g = 2 * (hs[-1] - x) / x.size
            t += 1
            for k in reversed(range(len(W))):
                gw, gb = hs[k].T @ g, g.sum(0)
                if k > 0:
                    g = (g @ W[k].T) * (1 - hs[k] ** 2)
                for p, gp, m, v in ((W, gw, mW, vW), (B, gb, mB, vB)):
                    m[k] = 0.9 * m[k] + 0.1 * gp
                    v[k] = 0.999 * v[k] + 0.001 * gp * gp
                    p[k] -= lr * (m[k] / (1 - 0.9 ** t)) / (np.sqrt(v[k] / (1 - 0.999 ** t)) + 1e-8)
    return {"kind": "autoencoder", "hidden": list(hidden), "layers": [[w.tolist(), b.tolist()] for w, b in zip(W, B)]}


def train_tree(z: np.ndarray, y: np.ndarray) -> dict:
    clf = DecisionTreeClassifier(max_depth=6, min_samples_leaf=40, class_weight="balanced", random_state=SEED).fit(z, y)
    t = clf.tree_
    cls = np.argmax(t.value[:, 0, :], axis=1)
    return {"feature": [int(f) if f >= 0 else 0 for f in t.feature], "threshold": [float(x) for x in t.threshold],
            "left": [int(x) for x in t.children_left], "right": [int(x) for x in t.children_right],
            "cls": [int(clf.classes_[c]) for c in cls], "nodes": int(t.node_count), "depth": int(clf.get_depth())}


def size_bytes(model: dict) -> dict:
    """Flash = constant tables (float32 / int16); RAM = detector state (60-frame ring etc.)."""
    nf = len(F.ML_FEATURES)
    if model["kind"] == "kmeans":
        params = model["k"] * nf
    else:
        params = sum(len(w) * len(w[0]) + len(b) for w, b in model["layers"])
    tree_nodes = model["tree"]["nodes"]
    flash = 4 * (params + 2 * nf) + tree_nodes * (4 + 2 + 2 + 2 + 1)
    ram = 60 * (4 * 2 + 1) + 10 * 4 * 3 + 256   # ring buffers + rule/policy state
    if model["kind"] == "autoencoder":
        ram += 4 * 2 * max(model["hidden"])
    return {"params": int(params), "flash_bytes_est": int(flash), "ram_bytes_est": int(ram)}


# ---------------- evaluation ----------------
def scores_for(fe: pd.DataFrame, model: dict) -> np.ndarray:
    z = D.standardize(D.ml_vector(fe, fe["age"].to_numpy()), model)
    gated = (fe["under_load"].to_numpy() == 1) & (fe["age"].to_numpy() >= model["warmup_s"])
    return np.where(gated, D.raw_score(z, model), 0.0)


def fp_per_10h(anom: np.ndarray, fr: pd.DataFrame, normal_mask: np.ndarray) -> tuple[float, int, float]:
    """Alarms raised on normal frames (runs fully inside normal data) per 10 hours of normal data."""
    a = np.where(normal_mask, anom, False)
    al = D.alarms(a, fr["session_id"].to_numpy(), N_CONSEC)
    hours = normal_mask.sum() / 3600.0
    return 10.0 * al.sum() / max(hours, 1e-9), int(al.sum()), float(hours)


def episode_detection(anom: np.ndarray, fr: pd.DataFrame, meta_eps: list) -> dict:
    al = D.alarms(anom, fr["session_id"].to_numpy(), N_CONSEC)
    first = fr.groupby("session_id").indices
    res: dict = {c: [0, 0] for c in CLASSES[1:]}
    lat: dict = {c: [] for c in CLASSES[1:]}
    creep_margin: list = []
    i_ev = fr["i_ev"].to_numpy()
    for e in meta_eps:
        idx = first[e["session"]]
        lo, hi = idx[0] + e["start"], idx[0] + min(e["end"] + GRACE_S, len(idx))
        res[e["label"]][1] += 1
        hit = np.flatnonzero(al[lo:hi])
        res[e["label"]][0] += int(hit.size > 0)
        if hit.size:
            lat[e["label"]].append(int(hit[0]))
            if e["label"] == "overcurrent_creep":
                creep_margin.append(float(22.0 - i_ev[lo + hit[0]]))   # A left before the 22 A protector
    out = {c: {"detected": d, "episodes": n, "rate": (d / n if n else None),
               "median_latency_s": (float(np.median(lat[c])) if lat[c] else None)} for c, (d, n) in res.items()}
    out["overcurrent_creep"]["median_margin_to_22A_at_alarm"] = float(np.median(creep_margin)) if creep_margin else None
    return out


def window_recall(anom: np.ndarray, fr: pd.DataFrame) -> dict:
    lab = fr["label"].to_numpy()
    return {c: (float(anom[lab == c].mean()) if (lab == c).any() else None) for c in CLASSES[1:]}


def pick_threshold(raw: np.ndarray, fr: pd.DataFrame, normal_mask: np.ndarray) -> float:
    cand = np.quantile(raw[(raw > 0) & normal_mask], [0.99, 0.995, 0.998, 0.999, 0.9995, 0.9998, 0.9999, 1.0])
    for thr in np.unique(np.concatenate([cand, cand * 1.25, cand * 1.5, cand * 2, cand * 3])):
        if fp_per_10h(raw >= thr, fr, normal_mask)[0] <= TARGET_FP_PER_10H:
            return float(thr)
    return float(raw.max() * 1.01)


def pattern_rules(fr: pd.DataFrame, fe: pd.DataFrame, cfg: R.RuleConfig) -> np.ndarray:
    """Vectorised pattern rules (identical semantics to rules.step) for threshold tuning."""
    valid = (fr["valid"].to_numpy() == 1) & np.isfinite(fr["i_ev"].to_numpy()) & np.isfinite(fr["v"].to_numpy())
    con = fr["contactor"].to_numpy() == 1
    i = np.nan_to_num(fr["i_ev"].to_numpy())
    loaded = valid & con & (i > cfg.load_a) & (fe["ready10"].to_numpy() == 1)
    sid = fr["session_id"].to_numpy()
    age = np.zeros(len(fr), dtype=np.int32)
    a, prev = 0, None
    for k in range(len(fr)):
        if sid[k] != prev:
            a, prev = 0, sid[k]
        a = a + 1 if loaded[k] else 0
        age[k] = a
    loaded = age >= cfg.warmup_s
    fl = np.zeros(len(fr), dtype=np.int32)
    fl |= np.where(loaded & (fe["std_i10"].to_numpy() > cfg.fluct_std_a), R.FLUCT_RULE, 0)
    fl |= np.where(loaded & ((fe["slope_vi10"].to_numpy() <= cfg.sag_slope) | (fe["vstd10"].to_numpy() >= cfg.sag_vstd)),
                   R.SAG_RULE, 0)
    over = valid & con & (i > cfg.creep_a)
    run = np.zeros(len(fr), dtype=np.int32)
    r, prev = 0, None
    for k in range(len(fr)):
        if sid[k] != prev:
            r, prev = 0, sid[k]
        r = r + 1 if over[k] else 0
        run[k] = r
    fl |= np.where(run >= cfg.creep_s, R.CREEP_RULE, 0)
    return fl


def tune_baseline(fr, fe, normal) -> R.RuleConfig:
    """Most sensitive threshold per pattern rule whose own alarms on validation
    normal data stay <= TARGET_FP_PER_10H / 3 (the three rules share the budget)."""
    cfg = R.RuleConfig()
    grids = {"fluct_std_a": [0.3, 0.4, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 5.0, 99.0],
             "sag_vstd": [0.6, 0.8, 1.0, 1.2, 1.6, 2.0, 3.0, 4.0, 99.0],
             "sag_slope": [-0.2, -0.3, -0.5, -0.8, -1.2, -99.0],
             "creep_a": [20.5, 20.75, 21.0, 21.25, 21.5]}
    bit = {"fluct_std_a": R.FLUCT_RULE, "sag_vstd": R.SAG_RULE, "sag_slope": R.SAG_RULE, "creep_a": R.CREEP_RULE}
    for key in ("fluct_std_a", "creep_a", "sag_slope", "sag_vstd"):
        for val in grids[key]:
            trial = R.RuleConfig(**{**cfg.__dict__, key: val})
            if key == "sag_slope":
                trial.sag_vstd = 99.0            # tune the two sag conditions one at a time
            anom = (pattern_rules(fr, fe, trial) & bit[key]) != 0
            if fp_per_10h(anom, fr, normal)[0] <= TARGET_FP_PER_10H / 3:
                setattr(cfg, key, val)
                break
        else:
            setattr(cfg, key, grids[key][-1])
    return cfg


def evaluate(fr, fe, model, eps, tuned: R.RuleConfig | None = None) -> dict:
    raw = scores_for(fe, model)
    ml = raw >= model["threshold"]
    flags = fe["flags"].to_numpy()
    base_pattern = (flags & R.PATTERN_FLAGS) != 0
    safety = (flags & R.SAFETY_FLAGS) != 0
    normal = normal_mask(fr)
    clean = is_clean(fr)
    out = {}
    variants = [("ml", ml), ("baseline_pattern_rules", base_pattern), ("safety_rules", safety),
                ("ml_plus_safety_rules", ml | safety), ("baseline_all_rules", base_pattern | safety),
                ("shipped_ml_plus_all_rules", ml | safety | base_pattern)]
    if tuned is not None:
        tp = pattern_rules(fr, fe, tuned) != 0
        variants += [("baseline_pattern_rules_tuned", tp), ("baseline_all_rules_tuned", tp | safety),
                     ("shipped_plus_tuned_pattern_rules", ml | safety | tp)]
    for name, anom in variants:
        fp_all = fp_per_10h(anom, fr, normal)
        fp_clean = fp_per_10h(anom, fr, normal & clean)
        out[name] = {"fp_per_10h_normal_frames": fp_all[0], "fp_alarms": fp_all[1], "normal_hours": fp_all[2],
                     "fp_per_10h_clean_sessions": fp_clean[0], "clean_hours": fp_clean[2],
                     "episode_detection": episode_detection(anom, fr, eps), "window_recall": window_recall(anom, fr)}
    # Class naming of ML alarms (tree) vs truth, on ML-anomalous frames inside ML-class episodes.
    lab = fr["label"].to_numpy()
    z = D.standardize(D.ml_vector(fe, fe["age"].to_numpy()), model)
    sel = ml & np.isin(lab, ML_CLASSES)
    if sel.any():
        pred = D.tree_predict(z[sel], model["tree"])
        truth = np.array([ML_CLASSES.index(x) + 1 for x in lab[sel]])
        out["ml_class_accuracy_on_detected"] = float((pred == truth).mean())
    return out


def main() -> None:
    MODELS.mkdir(exist_ok=True)
    REPORTS.mkdir(exist_ok=True)
    meta = json.loads((PROCESSED / "labeled_dataset.meta.json").read_text())
    tr_fr, tr_fe = prepare("train")
    va_fr, va_fe = prepare("val")
    te_fr, te_fe = prepare("test")

    ul = (tr_fe["under_load"].to_numpy() == 1) & (tr_fe["age"].to_numpy() >= WARMUP_S)
    normal_train = ul & (tr_fr["label"].to_numpy() == "normal") & is_clean(tr_fr)
    xall = D.ml_vector(tr_fe, tr_fe["age"].to_numpy())
    x = xall[normal_train]
    s0 = np.maximum(np.median(np.abs(x), axis=0), 0.01)
    u = D.compress(x, s0)
    mean, std = u.mean(0), np.maximum(u.std(0), 1e-3)
    base = {"s0": s0.tolist(), "mean": mean.tolist(), "std": std.tolist(), "zclip": ZCLIP, "warmup_s": WARMUP_S,
            "trend_age_s": D.TREND_AGE_S}
    z = D.standardize(x, base)

    # Class tree on labeled train frames under load (normal + ML classes).
    lab = tr_fr["label"].to_numpy()
    tsel = ul & np.isin(lab, ["normal", *ML_CLASSES])
    rng = np.random.default_rng(SEED)
    norm_idx = np.flatnonzero(tsel & (lab == "normal"))
    keep = np.concatenate([rng.choice(norm_idx, min(len(norm_idx), 60000), replace=False),
                           np.flatnonzero(tsel & (lab != "normal"))])
    zt = D.standardize(xall[keep], base)
    yt = np.array([0 if l == "normal" else ML_CLASSES.index(l) + 1 for l in lab[keep]])
    tree = train_tree(zt, yt)

    zs = z[rng.choice(len(z), min(len(z), 200000), replace=False)]
    candidates = [train_kmeans(zs, k) for k in (4, 8, 16)] + [train_autoencoder(zs)]
    va_normal = normal_mask(va_fr)
    results = []
    for c in candidates:
        m = {**base, **c, "tree": tree}
        raw = scores_for(va_fe, m)
        m["threshold"] = pick_threshold(raw, va_fr, va_normal)
        ev = evaluate(va_fr, va_fe, m, meta["splits"]["val"]["episodes"])
        ml_eps = ev["ml"]["episode_detection"]
        det = np.mean([ml_eps[k]["rate"] or 0 for k in ML_CLASSES])
        sz = size_bytes(m)
        ok = ev["ml"]["fp_per_10h_normal_frames"] <= 1.0 and sz["flash_bytes_est"] <= 50_000 and sz["ram_bytes_est"] <= 20_000
        name = f"{c['kind']}{c.get('k', '')}"
        results.append((ok, det, name, m, ev, sz))
        print(f"[val] {name:12s} thr={m['threshold']:.3f} fp/10h={ev['ml']['fp_per_10h_normal_frames']:.2f} "
              f"det(ML classes)={det:.3f} size={sz}")
    eligible = [r for r in results if r[0]] or results
    ok, det, name, best, val_ev, sz = max(eligible, key=lambda r: (r[1], -r[5]["params"]))
    print(f"[select] {name}")

    tuned = tune_baseline(va_fr, va_fe, va_normal)
    print("[baseline tuned on val]", tuned)
    val_ev = evaluate(va_fr, va_fe, best, meta["splits"]["val"]["episodes"], tuned)
    test_ev = evaluate(te_fr, te_fe, best, meta["splits"]["test"]["episodes"], tuned)
    best = {**best, "version": MODEL_VERSION, "name": name, "features": F.ML_FEATURES, "n_consec": N_CONSEC,
            "ml_classes": D.ML_CLASS_IDS, "rule_config": R.RuleConfig().__dict__, "rule_config_tuned_on_val_not_shipped": tuned.__dict__,
            "trained": now_iso(), "seed": SEED, "label": "MODEL: PUBLIC+SYNTHETIC DATA",
            "dataset": {"generator_version": meta["generator_version"], "seed": meta["seed"],
                        "train_sha256": meta["splits"]["train"]["sha256"]},
            "size": sz}
    path = MODELS / "anomaly_model_v1.json"
    path.write_text(json.dumps(best, indent=1))
    report = {"model_version": MODEL_VERSION, "selected": name, "model_sha256": sha256(path),
              "n_consec": N_CONSEC, "warmup_s": WARMUP_S, "target_fp_per_10h": TARGET_FP_PER_10H,
              "candidates_val": [{"name": r[2], "eligible": r[0], "val_ml_class_detection": r[1],
                                  "threshold": r[3]["threshold"], "size": r[5],
                                  "val_fp_per_10h": r[4]["ml"]["fp_per_10h_normal_frames"]} for r in results],
              "validation": val_ev, "test": test_ev, "tree": {"nodes": tree["nodes"], "depth": tree["depth"]}}
    (REPORTS / "anomaly_metrics.json").write_text(json.dumps(report, indent=2, default=float))
    print(json.dumps({k: test_ev[k]["fp_per_10h_normal_frames"] for k in test_ev if isinstance(test_ev[k], dict)}, indent=1))


if __name__ == "__main__":
    main()
