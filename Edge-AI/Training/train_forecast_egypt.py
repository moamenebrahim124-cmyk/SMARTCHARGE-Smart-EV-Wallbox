"""Run 4 Phase E2/E3 — weather-aware monthly forecast + segment-crossing probability.

    python training/train_forecast_egypt.py

Model v2 (scale-free, transfers between households):
  level L = mean of the last W observed days of kwh / dow_factor[dow]   (as v1)
  day j  : kwh_j = L * dow_factor[dow_j] * (1 + a*(CDD_j - CDD_w) + b*(HDD_j - HDD_w) + r*(ram_j - ram_w))
           CDD = max(0, Tmean - 24 C), HDD = max(0, 15 C - Tmean) (daily mean temperature),
           *_w = mean over the level window, ram = Ramadan day (0/1). Weekend effect = dow_factor.
  Future-day temperature: the DEPLOYABLE variant uses climatology (mean Tmean per calendar
  day of the training years; a 16-day forecast can replace it); the "oracle" variant uses
  the actual temperature (upper bound, reported only).
Baseline = linear extrapolation MTD / k * days (the Run 3 naive baseline); v1 also reported.

Datasets:
  * UCI daily kWh (PUBLIC-REAL, France) + Open-Meteo Paris/Sceaux temperature (REAL weather):
    train 2007-2008, val 2009, test 2010-01..10  -> the meaningful test (real consumption)
  * Egypt-model daily kWh (MODELED from Cairo weather, egypt_load.py): train 2021-2022, val 2023,
    test 2024-2025 -> sanity check only (the data were generated from the same temperatures)
  * the user's bills (config/egypt_household_profile.json) when provided
Choice on validation; ship v2 only if it beats the baseline on validation AND test of the
real-consumption dataset, otherwise ship the baseline and say so.

Segment-crossing probability: empirical distribution of the relative month-end error by
days elapsed (training months) -> P(month total > boundary).
"""
from __future__ import annotations

import calendar
import json
import sys
from pathlib import Path
from zoneinfo import ZoneInfo

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
import egypt_calendar as cal  # noqa: E402
import open_meteo as om  # noqa: E402
import train_forecast as T1  # noqa: E402
from common import MODELS, PROCESSED, REPORTS, now_iso  # noqa: E402

VERSION = "forecast-v2.0.0-weather"
CDD_BASE, HDD_BASE = 24.0, 15.0
ERR_Q = [round(x, 2) for x in np.linspace(0.05, 0.95, 19)]
BOUNDARIES = [50, 100, 200, 350, 650, 1000]


def weather_daily(name: str, tz: str) -> pd.DataFrame:
    d = om.daily_weather(om.load(name, ZoneInfo(tz)), CDD_BASE, ZoneInfo(tz))
    d["hdd"] = np.maximum(0.0, HDD_BASE - d["t_mean"])
    d["cdd"] = np.maximum(0.0, d["t_mean"] - CDD_BASE)
    return d[["t_mean", "cdd", "hdd"]]


def climatology(w: pd.DataFrame, years: tuple[int, int]) -> pd.DataFrame:
    sel = w[(w.index.year >= years[0]) & (w.index.year <= years[1])]
    doy = np.minimum(sel.index.dayofyear.to_numpy(), 365)
    c = sel.groupby(doy)["t_mean"].mean().reindex(range(1, 366)).interpolate(limit_direction="both")
    c = c.rolling(7, center=True, min_periods=1).mean()
    return c


def feats_for(days: pd.DatetimeIndex, w: pd.DataFrame, clim: pd.Series | None, egypt: bool) -> np.ndarray:
    if clim is None:
        t = w["t_mean"].reindex(days).to_numpy()
    else:
        t = clim.reindex(np.minimum(days.dayofyear.to_numpy(), 365)).to_numpy()
    ram = np.array([cal.is_ramadan(d.date()) for d in days], dtype=float) if egypt else np.zeros(len(days))
    return np.column_stack([np.maximum(0, t - CDD_BASE), np.maximum(0, HDD_BASE - t), ram])


def predict2(model: dict, daily: list[float], year: int, month: int, X: np.ndarray) -> dict:
    """X: features for every day of the month (observed days actual, future days per variant)."""
    k = len(daily)
    ndays = calendar.monthrange(year, month)[1]
    dows = [calendar.weekday(year, month, d) for d in range(1, ndays + 1)]
    W = model["level_window"]
    n = k if W <= 0 else min(k, W)
    obs = np.asarray(daily[-n:], float)
    f = np.asarray([model["dow_factor"][d] for d in dows[k - n:k]])
    coef = np.asarray(model["coef"])
    xw = X[k - n:k].mean(axis=0)
    rel_obs = 1 + (X[k - n:k] - xw) @ coef
    L = float(np.mean(obs / (f * np.maximum(rel_obs, 0.2))))
    rest = sum(L * model["dow_factor"][dows[j]] * max(0.2, 1 + float((X[j] - xw) @ coef)) for j in range(k, ndays))
    mtd = float(sum(daily))
    return {"mtd_kwh": mtd, "days_elapsed": k, "days_in_month": ndays, "predicted_kwh": mtd + rest}


def fit2(months: list[pd.Series], w: pd.DataFrame, egypt: bool, level_window: int) -> dict:
    base = T1.fit(months, level_window)
    base["trend"] = [0.0] * 12
    # least squares for coef on (kwh_j / (L_obs * dow_j) - 1) vs (x_j - x_w)
    rows, ys = [], []
    for m in months:
        X = feats_for(m.index, w, None, egypt)
        for k in (7, 10, 15):
            n = k if level_window <= 0 else min(k, level_window)
            L = T1.level(m.to_numpy()[:k], m.index[:k].dayofweek, base)
            xw = X[k - n:k].mean(axis=0)
            for j in range(k, len(m)):
                rows.append(X[j] - xw)
                ys.append(m.iloc[j] / (L * base["dow_factor"][m.index[j].dayofweek]) - 1.0)
    A, y = np.asarray(rows), np.asarray(ys)
    lam = 1e-3 * len(y)
    coef = np.linalg.solve(A.T @ A + lam * np.eye(A.shape[1]), A.T @ y)
    if not egypt:
        coef[2] = 0.0
    return {"dow_factor": base["dow_factor"], "level_window": level_window, "coef": [float(c) for c in coef]}


def evaluate2(model, months, w, clim, egypt) -> dict:
    rows = []
    for m in months:
        y, mo, actual = m.index[0].year, m.index[0].month, float(m.sum())
        Xa = feats_for(m.index, w, None, egypt)
        Xc = feats_for(m.index, w, clim, egypt)
        for k in T1.CHECK_DAYS:
            Xd = np.vstack([Xa[:k], Xc[k:]])   # observed days actual, future days climatology
            d = list(m.to_numpy()[:k])
            rows.append({"month": f"{y}-{mo:02d}", "k": k, "actual": actual,
                         "v2_climatology": predict2(model, d, y, mo, Xd)["predicted_kwh"],
                         "v2_oracle_weather": predict2(model, d, y, mo, Xa)["predicted_kwh"],
                         "naive": T1.naive(d, y, mo)})
    df = pd.DataFrame(rows)
    out = {"months": int(df["month"].nunique())}
    for c in ("v2_climatology", "v2_oracle_weather", "naive"):
        out[f"mae_{c}_kwh"] = float((df[c] - df["actual"]).abs().mean())
    out["by_days_elapsed"] = {int(k): {c: float((g[c] - g["actual"]).abs().mean()) for c in ("v2_climatology", "naive")}
                              for k, g in df.groupby("k")}
    return out, df


def v1_mae(months, level_window=14) -> float:
    m = json.loads((MODELS / "forecast_v1.json").read_text())
    return T1.evaluate(m, months)["mae_model_kwh"]


def err_quantiles(model, months, w, clim, egypt) -> dict:
    out = {}
    for k in range(1, 29):
        errs = []
        for m in months:
            if len(m) <= k:
                continue
            Xa, Xc = feats_for(m.index, w, None, egypt), feats_for(m.index, w, clim, egypt)
            p = predict2(model, list(m.to_numpy()[:k]), m.index[0].year, m.index[0].month, np.vstack([Xa[:k], Xc[k:]]))
            errs.append(float(m.sum()) / p["predicted_kwh"] - 1.0)
        out[str(k)] = [float(np.quantile(errs, q)) for q in ERR_Q]
    return out


def naive_err_quantiles(months) -> dict:
    out = {}
    for k in range(1, 29):
        errs = [float(m.sum()) / T1.naive(list(m.to_numpy()[:k]), m.index[0].year, m.index[0].month) - 1.0
                for m in months if len(m) > k]
        out[str(k)] = [float(np.quantile(errs, q)) for q in ERR_Q]
    return out


def crossing_probability(predicted: float, mtd: float, rel_q: list[float], boundary: float) -> float:
    """P(month total > boundary). Month total = predicted x (1 + e) with e from the empirical
    relative-error quantiles (piecewise-linear CDF; tails clamped to 2.5 % / 97.5 %).
    Already above the boundary -> 1."""
    if mtd > boundary:
        return 1.0
    totals = np.maximum(mtd, predicted * (1 + np.asarray(rel_q)))
    totals = np.maximum.accumulate(totals)
    cdf = float(np.interp(boundary, totals, ERR_Q, left=0.025, right=0.975))
    return 1.0 - cdf


def coverage(df: pd.DataFrame, qmap: dict, col: str) -> float:
    """Share of months whose actual lies inside the 10..90 % band (calibration of the probabilities)."""
    i10, i90 = ERR_Q.index(0.1), ERR_Q.index(0.9)
    inside = [(r[col] * (1 + qmap[str(r["k"])][i10]) <= r["actual"] <= r[col] * (1 + qmap[str(r["k"])][i90]))
              for _, r in df.iterrows()]
    return float(np.mean(inside))


def run_dataset(name, series, w, egypt, train, val, test, clim_years):
    tr, va, te = (T1.full_months(series, *x) for x in (train, val, test))
    clim = climatology(w, clim_years)
    cands = []
    for lw in (7, 14, 0):
        m = fit2(tr, w, egypt, lw)
        cands.append((evaluate2(m, va, w, clim, egypt)[0]["mae_v2_climatology_kwh"], lw, m))
    _, lw, model = min(cands, key=lambda c: c[0])
    val, _ = evaluate2(model, va, w, clim, egypt)
    test, df_test = evaluate2(model, te, w, clim, egypt)
    qm = err_quantiles(model, tr, w, clim, egypt)
    res = {"dataset": name, "train_months": len(tr), "val_months": len(va), "test_months": len(te),
           "level_window": lw, "coef_cdd_hdd_ramadan": model["coef"], "validation": val, "test": test,
           "test_band_coverage_10_90": coverage(df_test, qm, "v2_climatology"),
           "candidates_val_mae": {str(c[1]): c[0] for c in cands}}
    if name.startswith("uci"):
        res["v1_mae_val_kwh"], res["v1_mae_test_kwh"] = v1_mae(va), v1_mae(te)
    return res, model, qm, clim, te


def main() -> None:
    uci = T1.load(PROCESSED / "uci_daily_kwh.csv")
    w_paris = weather_daily("paris_sceaux_archive_2006_2010", "Europe/Paris")
    r_uci, m_uci, q_uci, _, _ = run_dataset("uci_paris_real", uci, w_paris, False,
                                            ("2007-01", "2008-12"), ("2009-01", "2009-12"), ("2010-01", "2010-10"), (2007, 2008))
    eg = pd.read_csv(PROCESSED / "egypt_daily_kwh.csv", parse_dates=["day"]).set_index("day")["kwh"]
    w_cairo = weather_daily("cairo_archive_2021_2025", "Africa/Cairo")
    r_eg, m_eg, q_eg, clim_eg, te_eg = run_dataset("egypt_model_MODELED", eg, w_cairo, True,
                                                   ("2021-01", "2022-12"), ("2023-01", "2023-12"), ("2024-01", "2025-12"), (2021, 2022))
    beats_val = r_uci["validation"]["mae_v2_climatology_kwh"] < r_uci["validation"]["mae_naive_kwh"]
    beats_test = r_uci["test"]["mae_v2_climatology_kwh"] < r_uci["test"]["mae_naive_kwh"]
    ship_v2 = bool(beats_val and beats_test)

    # Shipped model for Egyptian households: coefficients from the Egypt-model fit (Ramadan/CDD in Cairo),
    # only if the weather model beats the baseline on REAL consumption data; otherwise the baseline.
    naive_q = naive_err_quantiles(T1.full_months(eg, "2021-01", "2022-12"))
    shipped = {"version": VERSION if ship_v2 else "forecast-v2.0.0-baseline",
               "kind": "weather" if ship_v2 else "naive", "trained": now_iso(),
               "labels": ["≈ Approx.", "MODELED EGYPTIAN HOUSEHOLD (UNCALIBRATED)"],
               "dow_factor": m_eg["dow_factor"], "level_window": m_eg["level_window"], "coef": m_eg["coef"],
               "cdd_base_c": CDD_BASE, "hdd_base_c": HDD_BASE, "err_q_levels": ERR_Q,
               "rel_err_quantiles": q_eg if ship_v2 else naive_q,
               "cairo_climatology_tmean_doy": [round(float(x), 2) for x in clim_eg.to_numpy()],
               "boundaries_kwh": BOUNDARIES,
               "decision": ("v2 weather model beats linear extrapolation on validation and held-out test of REAL consumption "
                            "(UCI + Paris weather)") if ship_v2 else
                           ("v2 weather model did NOT beat linear extrapolation on both validation and test of REAL "
                            "consumption data; the baseline (MTD / k x days) is shipped, with empirical crossing probabilities")}
    (MODELS / "forecast_v2.json").write_text(json.dumps(shipped, indent=1))

    # golden vectors for ports (Egyptian test months)
    vecs = []
    for m in te_eg[:6]:
        y, mo = int(m.index[0].year), int(m.index[0].month)
        for k in (1, 5, 12, 26):
            d = [round(float(x), 3) for x in m.to_numpy()[:k]]
            v = {"year": y, "month": mo, "daily": d}
            v["expected"] = predict_shipped(shipped, d, y, mo)
            vecs.append(v)
    (MODELS / "forecast_vectors_v2.json").write_text(json.dumps(vecs, indent=1))

    # user bills
    bills = json.loads((Path(__file__).resolve().parents[1] / "config" / "egypt_household_profile.json").read_text(encoding="utf-8")).get("monthly_bills") or []
    bills = [b for b in bills if isinstance(b, dict) and b.get("kwh")]
    report = {"version": shipped["version"], "created": now_iso(), "shipped": shipped["kind"], "decision": shipped["decision"],
              "uci_paris_real": r_uci, "egypt_model_MODELED": r_eg,
              "user_bills": ("evaluated" if bills else "NOT PROVIDED - no evaluation against the user's bills possible"),
              "segment_crossing_probability": "empirical relative month-end error quantiles by days elapsed (training months)",
              "note": "Egypt-model results are a sanity check: the data were generated from the same Cairo temperatures."}
    (REPORTS / "forecast_metrics_v2.json").write_text(json.dumps(report, indent=2, default=float))
    for r in (r_uci, r_eg):
        print(r["dataset"], "lw", r["level_window"], "coef", np.round(r["coef_cdd_hdd_ramadan"], 4))
        for s in ("validation", "test"):
            x = r[s]
            print(f"  {s}: v2-clim {x['mae_v2_climatology_kwh']:.1f}  v2-oracle {x['mae_v2_oracle_weather_kwh']:.1f}  naive {x['mae_naive_kwh']:.1f}")
        if "v1_mae_test_kwh" in r:
            print(f"  v1 val {r['v1_mae_val_kwh']:.1f} test {r['v1_mae_test_kwh']:.1f}")
        print("  band coverage", round(r["test_band_coverage_10_90"], 2))
    print("SHIP", shipped["kind"], "-", shipped["decision"])


def predict_shipped(model: dict, daily: list[float], year: int, month: int) -> dict:
    """Prediction exactly as the Dart / JS ports compute it (climatology for future days)."""
    k = len(daily)
    ndays = calendar.monthrange(year, month)[1]
    mtd = float(sum(daily))
    if model["kind"] == "naive":
        pred = mtd / k * ndays
    else:
        clim = model["cairo_climatology_tmean_doy"]
        days = pd.date_range(f"{year}-{month:02d}-01", periods=ndays, freq="D")
        t = np.array([clim[min(d.dayofyear, 365) - 1] for d in days])
        ram = np.array([cal.is_ramadan(d.date()) for d in days], dtype=float)
        X = np.column_stack([np.maximum(0, t - model["cdd_base_c"]), np.maximum(0, model["hdd_base_c"] - t), ram])
        pred = predict2(model, daily, year, month, X)["predicted_kwh"]
    q = model["rel_err_quantiles"][str(min(k, 28))]
    probs = {str(b): round(crossing_probability(pred, mtd, q, b), 4) for b in model["boundaries_kwh"]}
    return {"mtd_kwh": mtd, "predicted_kwh": pred, "low_kwh": max(mtd, pred * (1 + q[ERR_Q.index(0.1)])),
            "high_kwh": max(mtd, pred * (1 + q[ERR_Q.index(0.9)])), "p_exceed": probs}


if __name__ == "__main__":
    main()
