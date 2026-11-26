"""Run 4 Phase E1 + hardware correction — EV-only anomaly model on Egyptian conditions.

    python training/train_anomaly_egypt.py

Hardware correction (user-confirmed): the box has ONE current sensor (EV line).
In REAL mode there is no house current, so the shipped detector must work
EV-only: ML inputs are already EV/voltage features (rstd_i10, slope_vi10,
vstd10, itrend60); the rules run with house_rules=False (no OVER_LIMIT, house
value ignored by the stale check); over_limit becomes a SIM-only class.

Steps (all choices on train/val; test splits used once for the report):
 1. BEFORE: Run 3 model v1 on the Egyptian test set (MODELED Egyptian normal
    conditions: summer-evening sag, AC load/inrush, Ramadan), both with its
    Run 3 rule set (house rules, SIM) and EV-only.
 2. Train v2 (EV-only) on normal frames of UCI train + Egyptian train, same
    candidate family as Run 3 (K-means 4/8/16, autoencoder), threshold on the
    union of UCI val + Egyptian val (<= 0.5 alarms / 10 h).
 3. AFTER: v2 on the Run 3 UCI test set and on the Egyptian test set.
Writes models/anomaly_model_v2.json (shipped default) + reports/anomaly_metrics_v2.json.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
import detector as D  # noqa: E402
import features as F  # noqa: E402
import rules as R  # noqa: E402
import train_anomaly as TA  # noqa: E402
from common import ML_CLASSES, MODELS, PROCESSED, REPORTS, SEED, now_iso, sha256  # noqa: E402

MODEL_VERSION = "anomaly-v2.0.0-egypt-evonly"
EV_ONLY = R.RuleConfig(house_rules=False)
SAG_VSTD_GRID = [1.2, 1.4, 1.6, 2.0, 2.5, 3.0, 4.0]
SIM_ONLY_CLASSES = ["over_limit"]
DETECTION_TOLERANCE_EPISODES = 1   # per class on the test split vs the Run 3 model (documented tolerance)


def load(name: str) -> pd.DataFrame:
    return pd.read_csv(PROCESSED / f"{name}.csv.gz", low_memory=False, dtype={"prov_anomaly": str})


def ev_only(fr: pd.DataFrame) -> pd.DataFrame:
    """REAL-box view: the house current does not exist."""
    fr = fr.copy()
    fr["i_house"] = np.nan
    return fr


def prepare(fr: pd.DataFrame, cfg: R.RuleConfig):
    fe = F.compute(fr)
    fe["flags"] = R.run(fr, fe, cfg)
    fe["age"] = D.load_age(fr, fe)
    return fr, fe


def pick_threshold_per_domain(model, domains) -> float:
    """Smallest threshold whose ML alarms stay <= TARGET_FP_PER_10H on EACH validation domain
    (UCI and Egyptian separately; iteration 2 - the union let the Egyptian domain reach 0.98 / 10 h)."""
    raws = [(TA.scores_for(fe, model), fr, TA.normal_mask(fr)) for fr, fe in domains]
    cand = np.unique(np.concatenate([np.quantile(r[(r > 0) & nm], [0.99, 0.995, 0.998, 0.999, 0.9995, 0.9998, 0.9999, 1.0])
                                     for r, _, nm in raws]))
    for thr in np.unique(np.concatenate([cand, cand * 1.25, cand * 1.5, cand * 2, cand * 3])):
        if all(TA.fp_per_10h(r >= thr, fr, nm)[0] <= TA.TARGET_FP_PER_10H for r, fr, nm in raws):
            return float(thr)
    return float(max(r.max() for r, _, _ in raws) * 1.01)


def tune_sag_vstd(domains) -> float:
    """The a-priori sag rule (V std >= 1.2 V, European feeder) fires on normal Egyptian voltage
    variation. Smallest grid value whose own alarms stay <= TARGET/3 on each validation domain."""
    for val in SAG_VSTD_GRID:
        cfg = R.RuleConfig(**{**EV_ONLY.__dict__, "sag_vstd": val})
        if all(TA.fp_per_10h((TA.pattern_rules(fr, fe, cfg) & R.SAG_RULE) != 0, fr, TA.normal_mask(fr))[0]
               <= TA.TARGET_FP_PER_10H / 3 for fr, fe in domains):
            return val
    return SAG_VSTD_GRID[-1]


def summary(ev: dict, variant: str = "shipped_ml_plus_all_rules", drop: list | None = None) -> dict:
    v = ev[variant]
    det = {k: f"{x['detected']}/{x['episodes']}" for k, x in v["episode_detection"].items()
           if x["episodes"] and k not in (drop or [])}
    return {"fp_per_10h": round(v["fp_per_10h_normal_frames"], 3), "fp_alarms": v["fp_alarms"],
            "normal_hours": round(v["normal_hours"], 1), "detected": det,
            "creep_median_latency_s": v["episode_detection"]["overcurrent_creep"]["median_latency_s"],
            "creep_margin_a": v["episode_detection"]["overcurrent_creep"].get("median_margin_to_22A_at_alarm")}


def fp_by_condition(fr, fe, model) -> dict:
    """ML + EV-only rule alarms per 10 h on Egyptian normal frames, by condition."""
    raw = TA.scores_for(fe, model)
    anom = (raw >= model["threshold"]) | ((fe["flags"].to_numpy() & (R.PATTERN_FLAGS | R.SAFETY_FLAGS)) != 0)
    normal = TA.normal_mask(fr)
    out = {}
    for name, m in {"all": np.ones(len(fr), bool),
                    "summer_evening": (fr["summer"] == 1).to_numpy() & (fr["evening"] == 1).to_numpy(),
                    "ramadan": (fr["ramadan"] == 1).to_numpy(),
                    "v_below_210": fr.groupby("session_id")["v"].transform(lambda s: s.quantile(0.1) < 210).to_numpy()}.items():
        r = TA.fp_per_10h(anom, fr, normal & m)
        out[name] = {"fp_per_10h": round(r[0], 3), "alarms": r[1], "hours": round(r[2], 1)}
    return out


def main() -> None:
    global EV_ONLY
    meta_u = json.loads((PROCESSED / "labeled_dataset.meta.json").read_text())
    meta_e = json.loads((PROCESSED / "egypt_dataset.meta.json").read_text())
    v1 = json.loads((MODELS / "anomaly_model_v1.json").read_text())

    u = {s: load(f"labeled_{s}") for s in ("train", "val", "test")}
    e = {s: load(f"egypt_{s}") for s in ("train", "val", "test")}
    eps_u = {s: meta_u["splits"][s]["episodes"] for s in u}
    eps_e = {s: meta_e["splits"][s]["episodes"] for s in e}

    # ---------- 1. BEFORE (Run 3 model v1)
    before = {}
    fr, fe = prepare(e["test"], R.RuleConfig())
    before["egypt_test_run3_rules_with_house_SIM"] = summary(TA.evaluate(fr, fe, v1, eps_e["test"]))
    fr, fe = prepare(ev_only(e["test"]), EV_ONLY)
    ev_b = TA.evaluate(fr, fe, v1, eps_e["test"])
    before["egypt_test_ev_only_REAL"] = summary(ev_b, drop=SIM_ONLY_CLASSES)
    before["egypt_test_ev_only_REAL_ml_only"] = summary(ev_b, "ml", drop=SIM_ONLY_CLASSES)
    before["egypt_test_ev_only_REAL_by_condition"] = fp_by_condition(fr, fe, v1)
    fr, fe = prepare(ev_only(u["test"]), EV_ONLY)
    before["uci_test_ev_only_REAL"] = summary(TA.evaluate(fr, fe, v1, eps_u["test"]), drop=SIM_ONLY_CLASSES)
    print("[before]", json.dumps(before, indent=1))

    # ---------- 2. train v2 EV-only on UCI train + Egyptian train
    sag_doms = [prepare(ev_only(df), EV_ONLY) for df in (u["val"], e["val"])]
    sag_vstd = tune_sag_vstd(sag_doms)
    EV_ONLY = R.RuleConfig(**{**EV_ONLY.__dict__, "sag_vstd": sag_vstd})
    print("[rules] sag_vstd tuned on validation:", sag_vstd)
    prepared = {}
    for key, df in [("u_train", u["train"]), ("e_train", e["train"]), ("u_val", u["val"]), ("e_val", e["val"]),
                    ("u_test", u["test"]), ("e_test", e["test"])]:
        prepared[key] = prepare(ev_only(df), EV_ONLY)
    trf = pd.concat([prepared["u_train"][0], prepared["e_train"][0]], ignore_index=True)
    tre = pd.concat([prepared["u_train"][1], prepared["e_train"][1]], ignore_index=True)
    ul = (tre["under_load"].to_numpy() == 1) & (tre["age"].to_numpy() >= TA.WARMUP_S)
    normal_train = ul & (trf["label"].to_numpy() == "normal") & TA.is_clean(trf)
    xall = D.ml_vector(tre, tre["age"].to_numpy())
    x = xall[normal_train]
    s0 = np.maximum(np.median(np.abs(x), axis=0), 0.01)
    uu = D.compress(x, s0)
    base = {"s0": s0.tolist(), "mean": uu.mean(0).tolist(), "std": np.maximum(uu.std(0), 1e-3).tolist(),
            "zclip": TA.ZCLIP, "warmup_s": TA.WARMUP_S, "trend_age_s": D.TREND_AGE_S}
    z = D.standardize(x, base)
    lab = trf["label"].to_numpy()
    tsel = ul & np.isin(lab, ["normal", *ML_CLASSES])
    rng = np.random.default_rng(SEED)
    norm_idx = np.flatnonzero(tsel & (lab == "normal"))
    keep = np.concatenate([rng.choice(norm_idx, min(len(norm_idx), 80000), replace=False),
                           np.flatnonzero(tsel & (lab != "normal"))])
    tree = TA.train_tree(D.standardize(xall[keep], base),
                         np.array([0 if l == "normal" else ML_CLASSES.index(l) + 1 for l in lab[keep]]))
    zs = z[rng.choice(len(z), min(len(z), 200000), replace=False)]
    candidates = [TA.train_kmeans(zs, k) for k in (4, 8, 16)] + [TA.train_autoencoder(zs)]

    # validation = UCI val + Egyptian val (session ids are disjoint by prefix)
    vaf = pd.concat([prepared["u_val"][0], prepared["e_val"][0]], ignore_index=True)
    vae = pd.concat([prepared["u_val"][1], prepared["e_val"][1]], ignore_index=True)
    va_eps = eps_u["val"] + eps_e["val"]
    va_normal = TA.normal_mask(vaf)
    results = []
    for c in candidates:
        m = {**base, **c, "tree": tree}
        m["threshold"] = pick_threshold_per_domain(m, [prepared["u_val"], prepared["e_val"]])
        ev = TA.evaluate(vaf, vae, m, va_eps)
        det = np.mean([ev["ml"]["episode_detection"][k]["rate"] or 0 for k in ML_CLASSES])
        sz = TA.size_bytes(m)
        ok = ev["ml"]["fp_per_10h_normal_frames"] <= 1.0 and sz["flash_bytes_est"] <= 50_000 and sz["ram_bytes_est"] <= 20_000
        name = f"{c['kind']}{c.get('k', '')}"
        results.append((ok, det, name, m, ev, sz))
        print(f"[val] {name:12s} thr={m['threshold']:.3f} fp/10h={ev['ml']['fp_per_10h_normal_frames']:.2f} det={det:.3f}")
    eligible = [r for r in results if r[0]] or results
    ok, det, name, best, val_ev, sz = max(eligible, key=lambda r: (r[1], -r[5]["params"]))
    print("[select]", name)

    # ---------- 3. AFTER
    after = {}
    ev_a = TA.evaluate(*prepared["e_test"], best, eps_e["test"])
    after["egypt_test_ev_only_REAL"] = summary(ev_a, drop=SIM_ONLY_CLASSES)
    after["egypt_test_ev_only_REAL_ml_only"] = summary(ev_a, "ml", drop=SIM_ONLY_CLASSES)
    after["egypt_test_ev_only_REAL_by_condition"] = fp_by_condition(*prepared["e_test"], best)
    ev_u = TA.evaluate(*prepared["u_test"], best, eps_u["test"])
    after["uci_test_ev_only_REAL"] = summary(ev_u, drop=SIM_ONLY_CLASSES)
    after["uci_test_ev_only_REAL_ml_only"] = summary(ev_u, "ml", drop=SIM_ONLY_CLASSES)
    fr, fe = prepare(e["test"], R.RuleConfig(**{**EV_ONLY.__dict__, "house_rules": True}))
    after["egypt_test_with_house_rules_SIM"] = summary(TA.evaluate(fr, fe, best, eps_e["test"]))
    print("[after]", json.dumps(after, indent=1))

    # tolerance check vs Run 3 model on the same EV-only views
    tol = {}
    for view in ("egypt_test_ev_only_REAL", "uci_test_ev_only_REAL"):
        for cls, s in after[view]["detected"].items():
            a = int(s.split("/")[0]); b = int(before[view]["detected"][cls].split("/")[0])
            tol[f"{view}:{cls}"] = {"before": before[view]["detected"][cls], "after": s,
                                    "within_tolerance": a >= b - DETECTION_TOLERANCE_EPISODES}

    best = {**best, "version": MODEL_VERSION, "name": name, "features": F.ML_FEATURES, "n_consec": TA.N_CONSEC,
            "ml_classes": D.ML_CLASS_IDS, "rule_config": EV_ONLY.__dict__, "sim_only_classes": SIM_ONLY_CLASSES,
            "feature_set": "EV-ONLY (EV current + box voltage; no house current)",
            "trained": now_iso(), "seed": SEED, "label": "MODEL: PUBLIC+SYNTHETIC+MODELED-EGYPT DATA",
            "dataset": {"uci": {"generator_version": meta_u["generator_version"], "train_sha256": meta_u["splits"]["train"]["sha256"]},
                        "egypt": {"generator_version": meta_e["generator_version"], "train_sha256": meta_e["splits"]["train"]["sha256"]}},
            "size": sz}
    path = MODELS / "anomaly_model_v2.json"
    path.write_text(json.dumps(best, indent=1))
    report = {"model_version": MODEL_VERSION, "iteration": 2,
              "iteration_note": ("iteration 1 (union-validation threshold, a-priori sag_vstd 1.2 V) gave 2.60 false "
                                 "alarms / 10 h on the Egyptian test split; iteration 2 changes (per-domain threshold, "
                                 "sag_vstd tuned) were chosen on validation only, but the test split has been seen twice"),
              "sag_vstd_tuned_on_val": sag_vstd, "selected": name, "model_sha256": sha256(path),
              "detection_tolerance_episodes_per_class": DETECTION_TOLERANCE_EPISODES,
              "candidates_val": [{"name": r[2], "eligible": r[0], "val_ml_class_detection": r[1],
                                  "threshold": r[3]["threshold"], "val_fp_per_10h": r[4]["ml"]["fp_per_10h_normal_frames"],
                                  "size": r[5]} for r in results],
              "before_run3_model_v1": before, "after_v2": after, "tolerance_check": tol,
              "validation_v2": summary(val_ev if "shipped_ml_plus_all_rules" in val_ev else TA.evaluate(vaf, vae, best, va_eps),
                                       drop=SIM_ONLY_CLASSES)}
    (REPORTS / "anomaly_metrics_v2.json").write_text(json.dumps(report, indent=2, default=float))
    print(json.dumps(tol, indent=1))


if __name__ == "__main__":
    main()
