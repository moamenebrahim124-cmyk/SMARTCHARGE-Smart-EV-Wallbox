"""Phase F2 — monthly household consumption forecast (backend + app, NOT on the ESP32).

    python training/train_forecast.py                       # UCI (public)
    python training/train_forecast.py --input own_daily.csv --source REAL --tag own
        (CSV columns: date,kwh[,valid]) — the project's own data later, no code changes

Model (scale-free, so it transfers between households):
  level L  = mean over the last min(k, W) observed days of kwh / dow_factor[dow]
             (W = level_window, chosen on validation; 0 = all observed days)
  day j>k  : kwh_j = L * dow_factor[dow_j] * (1 + trend[month] * (j - k) / 30)
  month-end = month-to-date + sum over the remaining days
dow_factor and the per-calendar-month trend are fitted on the training years.
Interval: empirical 10 / 90 % quantiles of the relative month-end error on the
training years (by days elapsed).

Split by time: train 2007-01 .. 2008-12, validation 2009, held-out test 2010-01 .. 2010-10.
MAE reported on the held-out test months vs a naive baseline (MTD / k * days in month).
Outputs models/forecast_v1.json, models/forecast_vectors.json (golden vectors for the
JS backend and Dart app ports), reports/forecast_metrics.json.
"""
from __future__ import annotations

import argparse
import calendar
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import MODELS, PROCESSED, REPORTS, now_iso, sha256  # noqa: E402

VERSION = "forecast-v1.0.0"
CHECK_DAYS = [3, 5, 10, 15, 20, 25]


def load(path: Path) -> pd.Series:
    d = pd.read_csv(path, parse_dates=["date"]).set_index("date")
    if "valid" in d:
        d = d[d["valid"] == 1]
    return d["kwh"].astype(float)


def full_months(s: pd.Series, start: str, end: str) -> list[pd.Series]:
    out = []
    for p in pd.period_range(start, end, freq="M"):
        days = pd.date_range(p.start_time, p.end_time.normalize(), freq="D")
        m = s.reindex(days)
        if m.notna().sum() >= len(days) - 1:          # at most one missing day: fill with month mean
            out.append(m.fillna(m.mean()))
    return out


def fit(months: list[pd.Series], level_window: int = 7) -> dict:
    allv = pd.concat(months)
    # Day-of-week factor relative to the surrounding 7-day mean.
    rel = allv / allv.rolling(7, center=True, min_periods=5).mean()
    dow = rel.groupby(rel.index.dayofweek).mean()
    dow = (dow / dow.mean()).reindex(range(7)).fillna(1.0)
    model = {"dow_factor": [float(x) for x in dow], "trend": [0.0] * 12, "level_window": level_window}
    # Per calendar month: least-squares slope of (actual / level-prediction - 1) vs horizon/30.
    for mo in range(1, 13):
        xs, ys = [], []
        for m in (m for m in months if m.index[0].month == mo):
            for k in (7, 10, 15):
                L = level(m.to_numpy()[:k], m.index[:k].dayofweek, model)
                for j in range(k, len(m)):
                    base = L * model["dow_factor"][m.index[j].dayofweek]
                    xs.append((j - k + 1) / 30.0)
                    ys.append(m.iloc[j] / base - 1.0)
        if len(xs) > 10:
            x, y = np.asarray(xs), np.asarray(ys)
            model["trend"][mo - 1] = float(np.clip((x @ y) / (x @ x), -0.5, 0.5))
    return model


def level(vals, dows, model) -> float:
    w = model.get("level_window", 7)
    n = len(vals) if w <= 0 else min(len(vals), w)
    v = np.asarray(vals[-n:], dtype=float)
    f = np.asarray([model["dow_factor"][d] for d in list(dows)[-n:]])
    return float(np.mean(v / f))


def predict(model: dict, daily: list[float], year: int, month: int) -> dict:
    """Month-end kWh from the observed daily kWh of the month so far (k = len(daily) >= 1)."""
    k = len(daily)
    ndays = calendar.monthrange(year, month)[1]
    dows = [calendar.weekday(year, month, d) for d in range(1, ndays + 1)]
    L = level(daily, dows[:k], model)
    tr = model["trend"][month - 1]
    rest = sum(L * model["dow_factor"][dows[j]] * (1 + tr * (j - k + 1) / 30.0) for j in range(k, ndays))
    mtd = float(sum(daily))
    pred = mtd + rest
    q = model.get("rel_err_quantiles", {}).get(str(min(k, 28)))
    lo, hi = (pred * (1 + q[0]), pred * (1 + q[1])) if q else (pred, pred)
    return {"mtd_kwh": mtd, "days_elapsed": k, "days_in_month": ndays, "predicted_kwh": pred,
            "low_kwh": max(mtd, lo), "high_kwh": max(mtd, hi)}


def naive(daily, year, month) -> float:
    return sum(daily) / len(daily) * calendar.monthrange(year, month)[1]


def evaluate(model, months) -> dict:
    rows = []
    for m in months:
        y, mo, actual = m.index[0].year, m.index[0].month, float(m.sum())
        for k in CHECK_DAYS:
            p = predict(model, list(m.to_numpy()[:k]), y, mo)["predicted_kwh"]
            rows.append({"month": f"{y}-{mo:02d}", "k": k, "actual": actual, "model": p, "naive": naive(list(m.to_numpy()[:k]), y, mo)})
    df = pd.DataFrame(rows)
    df["ae_model"] = (df["model"] - df["actual"]).abs()
    df["ae_naive"] = (df["naive"] - df["actual"]).abs()
    by_k = df.groupby("k").agg(mae_model=("ae_model", "mean"), mae_naive=("ae_naive", "mean"), actual_mean=("actual", "mean"))
    by_k["mape_model_pct"] = 100 * df.groupby("k").apply(lambda g: (g.ae_model / g.actual).mean(), include_groups=False)
    by_k["mape_naive_pct"] = 100 * df.groupby("k").apply(lambda g: (g.ae_naive / g.actual).mean(), include_groups=False)
    return {"months": int(df["month"].nunique()), "mae_model_kwh": float(df["ae_model"].mean()),
            "mae_naive_kwh": float(df["ae_naive"].mean()),
            "by_days_elapsed": {int(k): {c: float(v) for c, v in r.items()} for k, r in by_k.iterrows()}}


def quantiles(model, months) -> dict:
    out = {}
    for k in range(1, 29):
        errs = []
        for m in months:
            if len(m) <= k:
                continue
            p = predict({**model, "rel_err_quantiles": {}}, list(m.to_numpy()[:k]), m.index[0].year, m.index[0].month)
            errs.append(float(m.sum()) / p["predicted_kwh"] - 1.0)
        out[str(k)] = [float(np.quantile(errs, 0.1)), float(np.quantile(errs, 0.9))]
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", default=str(PROCESSED / "uci_daily_kwh.csv"))
    ap.add_argument("--source", default="PUBLIC-REAL:UCI-235")
    ap.add_argument("--tag", default="v1")
    ap.add_argument("--train", default="2007-01:2008-12")
    ap.add_argument("--val", default="2009-01:2009-12")
    ap.add_argument("--test", default="2010-01:2010-10")
    a = ap.parse_args()
    s = load(Path(a.input))
    tr, va, te = (full_months(s, *x.split(":")) for x in (a.train, a.val, a.test))
    # Level window chosen on VALIDATION only (0 = all days observed so far).
    cands = []
    for w in (7, 14, 0):
        for use_trend in (True, False):
            m = fit(tr, w)
            if not use_trend:
                m["trend"] = [0.0] * 12
            cands.append((evaluate(m, va)["mae_model_kwh"], w, m))
            print(f"  level_window={w or 'all'} trend={'on' if use_trend else 'off'}: val MAE {cands[-1][0]:.1f} kWh")
    _, w_best, model = min(cands, key=lambda c: c[0])
    model["rel_err_quantiles"] = quantiles(model, tr)
    val, test = evaluate(model, va), evaluate(model, te)
    model.update({"version": VERSION if a.tag == "v1" else f"forecast-{a.tag}", "trained": now_iso(),
                  "source": a.source, "labels": ["≈ Approx.", "TRAINED ON PUBLIC DATA (UCI)"] if "UCI" in a.source else ["≈ Approx."],
                  "train_months": len(tr), "input_sha256": sha256(Path(a.input)),
                  "definition": "see edge_ai/training/train_forecast.py docstring"})
    MODELS.mkdir(exist_ok=True)
    path = MODELS / f"forecast_{a.tag}.json"
    path.write_text(json.dumps(model, indent=1))
    # Golden vectors: the JS (cloud/lib/forecast.js) and Dart (app) ports must reproduce these.
    vecs = []
    for m in te[:6]:
        for k in (1, 4, 12, 26):
            vecs.append({"year": int(m.index[0].year), "month": int(m.index[0].month),
                         "daily": [round(float(x), 3) for x in m.to_numpy()[:k]]})
    for v in vecs:
        v["expected"] = predict(model, v["daily"], v["year"], v["month"])
    (MODELS / f"forecast_vectors_{a.tag}.json").write_text(json.dumps(vecs, indent=1))
    REPORTS.mkdir(exist_ok=True)
    (REPORTS / f"forecast_metrics_{a.tag}.json").write_text(json.dumps(
        {"version": model["version"], "train_months": len(tr), "validation": val, "test_heldout": test}, indent=2))
    print(f"train {len(tr)} months, val {len(va)}, test {len(te)}")
    print("val  MAE model %.1f kWh vs naive %.1f" % (val["mae_model_kwh"], val["mae_naive_kwh"]))
    print("test MAE model %.1f kWh vs naive %.1f" % (test["mae_model_kwh"], test["mae_naive_kwh"]))
    for k, r in test["by_days_elapsed"].items():
        print(f"  day {k:2d}: model {r['mae_model']:.1f} kWh ({r['mape_model_pct']:.1f} %)  naive {r['mae_naive']:.1f} ({r['mape_naive_pct']:.1f} %)  mean {r['actual_mean']:.0f}")


if __name__ == "__main__":
    main()
