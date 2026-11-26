"""Run 4 Phase C — Egypt-adapted household load model (MODELED, not measured).

    python training/egypt_load.py           # simulate 2021..2025 with the profile, calibrate to bills, export

No public minute-level Egyptian household dataset is assumed. The model is built
from components; every assumption is listed in ASSUMPTIONS and in the report:

  base     UCI (France) quarter-hour shape, re-weighted 50/50 with an Egyptian
           activity pattern (evening peak 19:00-00:00, late nights), Friday/
           Saturday weekend (later mornings), Ramadan pattern (low daytime,
           iftar peak at the computed sunset, activity until ~01:30, suhoor
           before the computed Fajr)
  AC       per unit from Cairo hourly temperature (Open-Meteo / ERA5) x HP;
           non-inverter units cycle the compressor at full power (with a 1 s
           start inrush in the 1 s datasets), inverter units modulate
  heater   electric water heater thermostat cycles at rated kW; daily energy
           grows when the weather is cold; morning / evening draw peaks
  season   follows from temperature (summer June-September AC dominance)

Calibration: if `monthly_bills` exist in config/egypt_household_profile.json,
two scale factors (base, AC) are fitted by non-negative least squares to the
bill kWh of each month and the per-month fit error is reported. Without bills
the profile is labeled `UNCALIBRATED - DEFAULT EGYPTIAN PROFILE`.
"""
from __future__ import annotations

import json
import sys
from dataclasses import dataclass, field
from datetime import date, timedelta
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
import egypt_calendar as cal  # noqa: E402
import open_meteo as om  # noqa: E402
from common import MODELS, PROCESSED, REPORTS, ROOT, SEED, now_iso  # noqa: E402

PROFILE_PATH = ROOT / "config" / "egypt_household_profile.json"
LABEL_DEFAULT = "≈ Approx."  # Run 7: one label for every non-measured value (was "DEFAULT - NOT USER DATA")
LABEL_UNCAL = "UNCALIBRATED - DEFAULT EGYPTIAN PROFILE"
MODEL_VERSION = "egypt-load-1.0.0"

# Default household (used only where the profile has no value; always labeled LABEL_DEFAULT = "≈ Approx.").
DEFAULTS = {
    "residents": 4,
    "air_conditioners": [{"hp": 1.5, "inverter": False}, {"hp": 1.5, "inverter": False}],
    "electric_water_heater": {"present": True, "kw": 1.5},
    "meter_type": "prepaid",
    "customer_service_fee_egp": 0.0,
    "ev": {"usable_battery_kwh": 40.0, "charger_setting_a": 16},   # Run 7: ≈ default battery
}
BASE_KWH_PER_DAY_4P = 6.0      # lighting, fridge, TV, fans, washing, cooking appliances (4 residents)
AC_KW_PER_HP = 0.746 * 1.25    # electrical input at full compressor load (EER ~ 2.7 W/W for older units)
AC_SETPOINT_C = 26.0           # compressor demand starts above this outdoor temperature
AC_FULL_LOAD_DT = 14.0         # outdoor T - 26 C at which the compressor runs 100 %
HEATER_KWH_PER_DAY_4P = (0.8, 3.2)   # warm .. cold day
PF = {"base": 0.90, "ac": 0.85, "heater": 1.0}

ASSUMPTIONS = [
    "base load 6 kWh/day for 4 residents, scaled linearly with residents",
    "base shape = 0.5 x UCI quarter-hour median shape (France, 2006-2008) + 0.5 x Egyptian activity pattern",
    "Egyptian pattern: evening peak 19:00-00:00 (x1.35-1.55), late nights, low 02:00-05:00",
    "weekend = Friday and Saturday: morning shifted 1.5 h later, +8 % energy",
    "Ramadan (Umm al-Qura month 9, +-1 day vs Egypt's announcement): daytime x0.7, iftar peak x1.7 for 90 min from the computed sunset, x1.35 until 01:30, suhoor x1.2 in the 75 min before the computed Fajr (19.5 deg)",
    "AC: electrical input 0.93 kW per HP; demand = clip((T - 26 C) / 14 K, 0, 1); use probability by hour 0.25 (morning) / 0.6 (13-18) / 0.9 (19-02) / 0.75 (02-07) for the first unit, x0.6 for each further unit",
    "non-inverter AC: compressor cycles at full power, 15 min period, duty 0.15 + 0.85 x demand, 1 s inrush x3 at each start (1 s datasets only)",
    "inverter AC: continuous 0.75 x rated x (0.25 + 0.75 x demand)",
    "water heater: daily energy 0.8 (T_mean >= 30 C) .. 3.2 kWh (T_mean <= 12 C) for 4 residents; 40 % drawn 06-09, 45 % 19-23, 15 % rest; thermostat cycles at rated kW",
    "power factor: base 0.90, AC 0.85, heater 1.0; supply 220 V nominal for current conversion",
    "weather: Open-Meteo ERA5 hourly 2 m temperature for the configured coordinates, local time Africa/Cairo (IANA tz)",
]

EG_PATTERN = np.array([0.95, 0.75, 0.55, 0.5, 0.5, 0.55, 0.75, 0.9, 0.85, 0.8, 0.8, 0.8,
                       0.85, 0.9, 1.0, 1.0, 0.95, 1.0, 1.15, 1.35, 1.5, 1.55, 1.5, 1.25])
AC_USE_BY_HOUR = np.array([0.9, 0.9, 0.75, 0.75, 0.75, 0.75, 0.75, 0.25, 0.25, 0.25, 0.25, 0.25,
                           0.25, 0.6, 0.6, 0.6, 0.6, 0.6, 0.6, 0.9, 0.9, 0.9, 0.9, 0.9])


# ---------------------------------------------------------------- profile
@dataclass
class Profile:
    raw: dict
    values: dict
    labels: dict = field(default_factory=dict)   # field -> "USER" | LABEL_DEFAULT

    @property
    def bills(self) -> list:
        return [b for b in self.raw.get("monthly_bills", []) or []
                if isinstance(b, dict) and b.get("kwh") not in (None, "") and b.get("month")]


def load_profile(path: Path = PROFILE_PATH) -> Profile:
    raw = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    vals, labels = {}, {}
    for k in ("latitude", "longitude", "city"):
        vals[k] = raw.get(k) if raw.get(k) is not None else {"latitude": 30.04, "longitude": 31.24, "city": "Cairo"}[k]
        labels[k] = "USER" if raw.get(k) is not None else LABEL_DEFAULT
    for k in ("residents", "meter_type", "customer_service_fee_egp"):
        v = raw.get(k)
        vals[k], labels[k] = (v, "USER") if v not in (None, "") else (DEFAULTS[k], LABEL_DEFAULT)
    acs = [a for a in raw.get("air_conditioners", []) or [] if isinstance(a, dict) and a.get("hp")]
    vals["air_conditioners"], labels["air_conditioners"] = (acs, "USER") if acs else (DEFAULTS["air_conditioners"], LABEL_DEFAULT)
    wh = raw.get("electric_water_heater") or {}
    if wh.get("present") is None:
        vals["electric_water_heater"], labels["electric_water_heater"] = DEFAULTS["electric_water_heater"], LABEL_DEFAULT
    else:
        vals["electric_water_heater"] = {"present": bool(wh["present"]), "kw": wh.get("kw") or 1.5}
        labels["electric_water_heater"] = "USER" if wh.get("kw") or not wh["present"] else "USER (kw DEFAULT)"
    ev = raw.get("ev") or {}
    vals["ev"] = {"usable_battery_kwh": ev.get("usable_battery_kwh") or DEFAULTS["ev"]["usable_battery_kwh"],
                  "charger_setting_a": ev.get("charger_setting_a") or DEFAULTS["ev"]["charger_setting_a"]}
    labels["ev.usable_battery_kwh"] = "USER" if ev.get("usable_battery_kwh") else LABEL_DEFAULT
    labels["ev.charger_setting_a"] = "USER" if ev.get("charger_setting_a") else LABEL_DEFAULT
    return Profile(raw, vals, labels)


# ---------------------------------------------------------------- shapes
def uci_quarter_hour_shape() -> np.ndarray:
    """96 quarter-hour medians of UCI household power (train years), normalised to mean 1."""
    df = pd.read_csv(PROCESSED / "uci_clean_1min.csv.gz", parse_dates=["ts"], usecols=["ts", "p_kw", "valid"])
    df = df[(df["valid"] == 1) & (df["ts"] < "2009-01-01")]
    qh = (df["ts"].dt.hour * 4 + df["ts"].dt.minute // 15).to_numpy()
    med = pd.Series(df["p_kw"].to_numpy()).groupby(qh).median().reindex(range(96)).interpolate().to_numpy()
    return med / med.mean()


def _minute_pattern(d: date, uci_shape: np.ndarray, lat: float, lon: float) -> np.ndarray:
    """Relative base-load level for each minute of the local day (mean ~1 on a normal weekday)."""
    m = np.arange(1440)
    hour = m / 60.0
    eg = np.interp(hour, np.arange(24) + 0.5, EG_PATTERN, period=24)
    if cal.is_weekend(d):  # later mornings
        eg = np.interp((hour - 1.5) % 24, np.arange(24) + 0.5, EG_PATTERN, period=24) * 1.08
    uci = uci_shape[m // 15]
    if cal.is_ramadan(d):
        fajr, ss = cal.sun_times(d, lat, lon)
        eg = np.full(1440, 0.7)
        eg[(hour >= ss) & (hour < ss + 1.5)] = 1.7          # iftar: cooking, lighting
        eg[(hour >= ss + 1.5) | (hour < 1.5)] = np.maximum(eg[(hour >= ss + 1.5) | (hour < 1.5)], 1.35)
        eg[(hour >= fajr - 1.25) & (hour < fajr)] = 1.2      # suhoor
        eg[(hour >= fajr) & (hour < fajr + 3)] = 0.5         # sleep after Fajr
        uci = np.ones(1440)
    return 0.5 * uci + 0.5 * eg


# ---------------------------------------------------------------- simulation
def simulate(start: str, end: str, profile: Profile, temp_local: pd.Series, seed: int = SEED,
             base_scale: float = 1.0, ac_scale: float = 1.0, uci_shape: np.ndarray | None = None) -> pd.DataFrame:
    """Minute-resolution household load for local days [start, end] (inclusive).
    Returns columns ts (naive local), temp_c, base_kw, ac_kw, heater_kw, total_kw, ac_start, weekend, ramadan."""
    rng = np.random.default_rng(seed)
    v = profile.values
    lat, lon = v["latitude"], v["longitude"]
    uci_shape = uci_quarter_hour_shape() if uci_shape is None else uci_shape
    res = float(v["residents"])
    base_kwh = BASE_KWH_PER_DAY_4P * res / 4.0
    acs = v["air_conditioners"]
    wh = v["electric_water_heater"]
    days = pd.date_range(start, end, freq="D")
    out = []
    for day in days:
        d = day.date()
        ts = pd.date_range(day, periods=1440, freq="min")
        t = temp_local.reindex(ts, method=None)
        t = t.interpolate(limit_direction="both") if t.isna().any() else t
        if t.isna().all():
            t = temp_local.asof(ts) if len(temp_local) else pd.Series(25.0, index=ts)
        temp = t.to_numpy(dtype=float)
        hour = np.arange(1440) // 60
        # base
        pat = _minute_pattern(d, uci_shape, lat, lon)
        base = base_kwh / 24.0 * pat * (1 + 0.08 * rng.standard_normal(1440).cumsum() / np.sqrt(1440)) * base_scale
        base = np.maximum(base, 0.05)
        # AC
        ac = np.zeros(1440)
        starts = np.zeros(1440, dtype=bool)
        demand = np.clip((temp - AC_SETPOINT_C) / AC_FULL_LOAD_DT, 0, 1)
        use_hour = AC_USE_BY_HOUR.copy()
        if cal.is_ramadan(d):
            use_hour = np.roll(use_hour, 1)
        for ui, u in enumerate(acs):
            kw = float(u["hp"]) * AC_KW_PER_HP
            on_hours = rng.random(24) < use_hour * (0.6 ** ui)
            on = on_hours[hour] & (demand > 0)
            if u.get("inverter"):
                ac += np.where(on, 0.75 * kw * (0.25 + 0.75 * demand), 0.0)
            else:
                per = 15
                phase = rng.integers(0, per)
                duty = 0.15 + 0.85 * demand
                cyc = ((np.arange(1440) + phase) % per) < np.round(duty * per)
                comp = on & cyc
                ac += np.where(comp, kw, 0.0)
                starts |= comp & ~np.concatenate([[False], comp[:-1]])
        ac *= ac_scale
        # water heater
        heater = np.zeros(1440)
        if wh.get("present"):
            kw = float(wh.get("kw") or 1.5)
            tmean = float(np.nanmean(temp))
            lo, hi = HEATER_KWH_PER_DAY_4P
            e_day = (hi - (hi - lo) * np.clip((tmean - 12) / 18, 0, 1)) * res / 4.0
            w = np.full(1440, 0.15 / (1440 - 180 - 240))
            w[6 * 60:9 * 60] = 0.40 / 180
            w[19 * 60:23 * 60] = 0.45 / 240
            on_min = int(round(e_day / kw * 60))
            if on_min > 0:
                # thermostat cycles of 8-20 min placed by the draw weights
                left = on_min
                while left > 0:
                    L = int(min(left, rng.integers(8, 21)))
                    a = int(rng.choice(1440, p=w / w.sum()))
                    heater[a:a + L] = kw
                    left -= L
        total = base + ac + heater
        out.append(pd.DataFrame({"ts": ts, "temp_c": temp, "base_kw": base, "ac_kw": ac, "heater_kw": heater,
                                 "total_kw": total, "ac_start": starts, "weekend": cal.is_weekend(d),
                                 "ramadan": cal.is_ramadan(d)}))
    return pd.concat(out, ignore_index=True)


def monthly_kwh(sim: pd.DataFrame) -> pd.DataFrame:
    g = sim.groupby(sim["ts"].dt.to_period("M"))
    return pd.DataFrame({k: g[f"{k}_kw"].sum() / 60.0 for k in ("base", "ac", "heater", "total")})


def calibrate(profile: Profile, temp_local: pd.Series, seed: int = SEED) -> dict:
    """NNLS fit of (base_scale, ac_scale) to the user's bill kWh. Heater kept at the model value."""
    bills = profile.bills
    if not bills:
        return {"status": LABEL_UNCAL, "base_scale": 1.0, "ac_scale": 1.0, "months": []}
    months = sorted({b["month"] for b in bills})
    lo = pd.Period(months[0], "M").start_time
    hi = pd.Period(months[-1], "M").end_time.normalize()
    if temp_local.index.min() > lo or temp_local.index.max() < hi:
        return {"status": "CALIBRATION BLOCKED - no weather data for the bill months (run open_meteo.py)",
                "base_scale": 1.0, "ac_scale": 1.0, "months": []}
    m = monthly_kwh(simulate(str(lo.date()), str(hi.date()), profile, temp_local, seed))
    rows = []
    for b in bills:
        p = pd.Period(b["month"], "M")
        if p in m.index:
            rows.append((b["month"], float(b["kwh"]), m.loc[p, "base"], m.loc[p, "ac"], m.loc[p, "heater"]))
    if not rows:
        return {"status": LABEL_UNCAL, "base_scale": 1.0, "ac_scale": 1.0, "months": []}
    from scipy.optimize import nnls
    A = np.array([[r[2], r[3]] for r in rows])
    y = np.array([r[1] - r[4] for r in rows])
    (bs, acs), _ = nnls(A, y)
    if len(rows) == 1 or acs == 0:
        bs = max(bs, 0.05)
    months_out = []
    for mo, kwh, b, a, h in rows:
        fit = bs * b + acs * a + h
        months_out.append({"month": mo, "bill_kwh": kwh, "model_kwh": round(fit, 1), "error_kwh": round(fit - kwh, 1),
                           "error_pct": round(100 * (fit - kwh) / kwh, 1) if kwh else None})
    errs = np.array([abs(x["error_kwh"]) for x in months_out])
    return {"status": "CALIBRATED TO USER BILLS", "base_scale": float(bs), "ac_scale": float(acs),
            "months": months_out, "mae_kwh": float(errs.mean()),
            "mape_pct": float(np.mean([abs(x["error_pct"]) for x in months_out if x["error_pct"] is not None]))}


def cairo_temperature(cache_name: str = "cairo_archive_2021_2025") -> pd.Series:
    return om.hourly_local_series(om.load(cache_name))


def export_dart_profile(sim: pd.DataFrame, label: str, path: Path) -> None:
    """Quarter-hour mean house power (kW) per month x {weekday, weekend} + one Ramadan profile."""
    s = sim.copy()
    s["qh"] = s["ts"].dt.hour * 4 + s["ts"].dt.minute // 15
    s["month"] = s["ts"].dt.month
    nr = s[~s["ramadan"]]
    tables = {}
    for wk in (False, True):
        g = nr[nr["weekend"] == wk].groupby(["month", "qh"])["total_kw"].mean().unstack().reindex(range(1, 13))
        tables["weekend" if wk else "weekday"] = np.round(g.to_numpy(), 3)
    ram = np.round(s[s["ramadan"]].groupby("qh")["total_kw"].mean().reindex(range(96)).to_numpy(), 3)
    rows = lambda a: ",\n".join("    [" + ", ".join(f"{x:.3f}" for x in r) + "]" for r in a)  # noqa: E731
    path.write_text(f"""// GENERATED by edge_ai/training/egypt_load.py ({MODEL_VERSION}) - do not edit.
// Egypt-adapted household load model: MODELED (not measured). {label}.
// Quarter-hour mean house power in kW (96 values per day) for each month,
// weekdays and Friday/Saturday weekends, plus one Ramadan-day profile.
// Inputs: Cairo hourly temperature 2021-2025 (Open-Meteo / ERA5, CC BY 4.0),
// UCI base shape (CC BY 4.0), assumptions in edge_ai/reports/egypt_load_model.json.

const String egyptProfileLabel = '{label}';

const List<List<double>> egyptWeekdayKw = [
{rows(tables['weekday'])},
];

const List<List<double>> egyptWeekendKw = [
{rows(tables['weekend'])},
];

const List<double> egyptRamadanKw = [{", ".join(f"{x:.3f}" for x in ram)}];
""", encoding="utf-8")


def main() -> None:
    prof = load_profile()
    temp = cairo_temperature()
    calib = calibrate(prof, temp)
    sim = simulate("2021-01-01", "2025-12-31", prof, temp, SEED, calib["base_scale"], calib["ac_scale"])
    m = monthly_kwh(sim)
    label = calib["status"] if calib["status"] != LABEL_UNCAL else LABEL_UNCAL
    PROCESSED.mkdir(exist_ok=True)
    sim.to_csv(PROCESSED / "egypt_load_1min.csv.gz", index=False, float_format="%.4f",
               compression={"method": "gzip", "mtime": 0})
    daily = sim.groupby(sim["ts"].dt.date)["total_kw"].sum() / 60.0
    pd.DataFrame({"day": daily.index, "kwh": daily.round(3).to_numpy()}).to_csv(PROCESSED / "egypt_daily_kwh.csv", index=False)
    by_month = m.groupby(m.index.month).mean().round(1)
    report = {"model_version": MODEL_VERSION, "created": now_iso(), "seed": SEED, "label": label,
              "statement": "Egyptian household behaviour is MODELED, calibrated to the user's bills where provided - "
                           "not measured by this project's sensors.",
              "profile_labels": prof.labels, "profile_values_used": prof.values, "assumptions": ASSUMPTIONS,
              "calibration": calib,
              "weather": {"source": "Open-Meteo archive (ERA5)", "cache": "data/raw/open_meteo/cairo_archive_2021_2025.json",
                          "license": om.LICENSE},
              "mean_monthly_kwh_by_calendar_month_2021_2025": {int(k): v for k, v in by_month["total"].items()},
              "component_share_pct": {k: round(100 * m[k].sum() / m["total"].sum(), 1) for k in ("base", "ac", "heater")},
              "annual_kwh_mean": round(float(m["total"].sum() / 5), 0)}
    REPORTS.mkdir(exist_ok=True)
    (REPORTS / "egypt_load_model.json").write_text(json.dumps(report, indent=2, default=str))
    dart = ROOT.parent / "smartcharge" / "lib" / "simulator" / "egypt_house_profile.dart"
    export_dart_profile(sim, label, dart)
    print(json.dumps({k: report[k] for k in ("label", "mean_monthly_kwh_by_calendar_month_2021_2025",
                                              "component_share_pct", "annual_kwh_mean")}, indent=1))


if __name__ == "__main__":
    main()
