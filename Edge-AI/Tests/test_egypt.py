"""Run 4 Phase G (Python side): weather client + tz/DST, Egyptian calendar, load model,
calibration, Egyptian dataset, EV-only anomaly model v2, forecast v2 + crossing probability."""
import json
import math
from datetime import date
from pathlib import Path

import numpy as np
import pandas as pd
import pytest

import egypt_calendar as cal
import egypt_load as EL
import open_meteo as om
import rules as R
import train_forecast_egypt as TFE
from common import MODELS, PROCESSED, REPORTS, SHIPPED_ANOMALY_MODEL

FX = Path(__file__).resolve().parent / "fixtures" / "open_meteo_cairo_subset.json"


# ---- 3. Open-Meteo client with recorded fixtures; tz / DST ----
def test_open_meteo_fixture_parse_and_dst():
    df = om.parse(json.loads(FX.read_text()))
    assert len(df) == 120 and df["temp_c"].notna().all()
    loc = df.set_index("ts_utc")["ts_local"]
    # Egypt DST 2023: starts Fri 2023-04-28 00:00 local (UTC+2 -> UTC+3), ends Thu 2023-10-26 24:00.
    assert loc[pd.Timestamp("2023-04-27 12:00", tz="UTC")].utcoffset().total_seconds() == 2 * 3600
    assert loc[pd.Timestamp("2023-04-28 12:00", tz="UTC")].utcoffset().total_seconds() == 3 * 3600
    assert loc[pd.Timestamp("2023-10-26 12:00", tz="UTC")].utcoffset().total_seconds() == 3 * 3600
    assert loc[pd.Timestamp("2023-10-27 12:00", tz="UTC")].utcoffset().total_seconds() == 2 * 3600
    assert loc[pd.Timestamp("2024-07-15 12:00", tz="UTC")].utcoffset().total_seconds() == 3 * 3600


def test_open_meteo_rejects_non_gmt_response():
    body = json.loads(FX.read_text())
    body["utc_offset_seconds"] = 7200
    with pytest.raises(ValueError):
        om.parse(body)


def test_local_series_handles_dst_gap_and_repeat():
    s = om.hourly_local_series(om.parse(json.loads(FX.read_text())))
    assert s.index.is_monotonic_increasing and not s.index.has_duplicates


def test_cooling_degree_hours():
    assert list(om.cooling_degree_hours([20, 24, 30.5])) == [0.0, 0.0, 6.5]
    d = om.daily_weather(om.parse(json.loads(FX.read_text())))
    assert (d["cdd"] == d["cdh"] / 24).all()
    assert d.loc["2024-07-15", "cdh"] > 50          # hot Cairo July day


def test_open_meteo_provenance_cached():
    for name in ("cairo_archive_2021_2025", "paris_sceaux_archive_2006_2010"):
        meta = json.loads((om.CACHE / f"{name}.json.meta.json").read_text())
        assert meta["sha256"] and meta["license"].startswith("Open-Meteo") and meta["params"]["timezone"] == "GMT"


# ---- 4. calendar + load model ----
def test_ramadan_and_weekend_computed():
    assert cal.is_ramadan(date(2024, 3, 20)) and not cal.is_ramadan(date(2024, 4, 15))
    assert cal.ramadan_days(2025, 3) >= 29
    assert cal.is_weekend(date(2026, 10, 30)) and cal.is_weekend(date(2026, 10, 31))   # Fri, Sat
    assert not cal.is_weekend(date(2026, 11, 1))                                       # Sunday = workday
    fajr, ss = cal.sun_times(date(2024, 3, 20))
    assert 4.0 < fajr < 5.0 and 17.8 < ss < 18.4          # Cairo, local time (no DST in March 2024)
    _, ss_summer = cal.sun_times(date(2024, 7, 1))
    assert 19.8 < ss_summer < 20.2                         # DST shifts sunset to ~20:00 local


@pytest.fixture(scope="module")
def shape():
    return EL.uci_quarter_hour_shape()


def _temp(days: pd.DatetimeIndex, t: float) -> pd.Series:
    idx = pd.date_range(days[0], days[-1] + pd.Timedelta(hours=23), freq="h")
    return pd.Series(t, index=idx)


def _prof(**kw):
    return EL.Profile({}, {**EL.load_profile(Path("nonexistent")).values, **kw})


def test_ac_load_responds_to_temperature(shape):
    p = _prof()
    days = pd.date_range("2024-07-01", "2024-07-07")
    hot = EL.simulate("2024-07-01", "2024-07-07", p, _temp(days, 38), seed=1, uci_shape=shape)
    mild = EL.simulate("2024-07-01", "2024-07-07", p, _temp(days, 22), seed=1, uci_shape=shape)
    assert mild["ac_kw"].sum() == 0 and hot["ac_kw"].sum() / 60 > 20
    inv = EL.simulate("2024-07-01", "2024-07-07", _prof(air_conditioners=[{"hp": 1.5, "inverter": True}]),
                      _temp(days, 38), seed=1, uci_shape=shape)
    assert inv["ac_start"].sum() == 0 and hot["ac_start"].sum() > 0     # only non-inverter units cycle


def test_weekend_is_friday_saturday_with_later_morning(shape):
    p = _prof(air_conditioners=[], electric_water_heater={"present": False})
    days = pd.date_range("2024-11-01", "2024-11-03")          # Fri, Sat, Sun
    sim = EL.simulate("2024-11-01", "2024-11-03", p, _temp(days, 20), seed=2, uci_shape=shape)
    sim["d"] = sim["ts"].dt.date
    morning = sim[(sim["ts"].dt.hour >= 6) & (sim["ts"].dt.hour < 8)].groupby("d")["base_kw"].mean()
    assert bool(sim.groupby("d")["weekend"].first().tolist() == [True, True, False])
    assert morning.iloc[0] < morning.iloc[2] and morning.iloc[1] < morning.iloc[2]


def test_ramadan_shifts_evening_peak_to_iftar(shape):
    p = _prof(air_conditioners=[], electric_water_heater={"present": False})
    days = pd.date_range("2024-03-18", "2024-03-18")
    sim = EL.simulate("2024-03-18", "2024-03-18", p, _temp(days, 20), seed=3, uci_shape=shape)
    assert sim["ramadan"].all()
    _, ss = cal.sun_times(date(2024, 3, 18))
    h = sim["ts"].dt.hour + sim["ts"].dt.minute / 60
    iftar = sim[(h >= ss) & (h < ss + 1.5)]["base_kw"].mean()
    noon = sim[(h >= 11) & (h < 13)]["base_kw"].mean()
    assert iftar > 1.4 * noon
    peak_h = float(h[sim["base_kw"].rolling(30, center=True).mean().idxmax()])
    assert ss - 0.25 <= peak_h <= ss + 1.75              # daily peak sits at iftar (computed sunset)


def test_calibration_fits_bills(shape, monkeypatch):
    temp = EL.cairo_temperature()
    p = _prof()
    sim = EL.simulate("2024-06-01", "2024-08-31", p, temp, seed=EL.SEED, uci_shape=shape)
    m = EL.monthly_kwh(sim)
    # bills = 0.8 x base + 1.2 x AC + heater -> NNLS must recover the scales (same seed => same draws)
    bills = [{"month": str(k), "kwh": float(0.8 * r.base + 1.2 * r.ac + r.heater), "amount_egp": None} for k, r in m.iterrows()]
    prof = EL.Profile({"monthly_bills": bills}, p.values)
    monkeypatch.setattr(EL, "uci_quarter_hour_shape", lambda: shape)
    c = EL.calibrate(prof, temp)
    assert c["status"] == "CALIBRATED TO USER BILLS"
    assert c["base_scale"] == pytest.approx(0.8, abs=0.05) and c["ac_scale"] == pytest.approx(1.2, abs=0.05)
    assert c["mae_kwh"] < 5


def test_uncalibrated_without_bills():
    assert EL.calibrate(_prof(), pd.Series(dtype=float))["status"] == EL.LABEL_UNCAL
    r = json.loads((REPORTS / "egypt_load_model.json").read_text())
    assert r["label"] == EL.LABEL_UNCAL and "MODELED" in r["statement"]
    household = {k: v for k, v in r["profile_labels"].items() if k not in ("city", "latitude", "longitude")}
    assert all(v != "USER" for v in household.values())   # template is empty: nothing invented


def test_profile_has_no_invented_user_data():
    # Run 7: the user entered ONE real bill (July 2026); nothing else is filled in.
    raw = json.loads(EL.PROFILE_PATH.read_text(encoding="utf-8"))
    assert raw["monthly_bills"] == [{"month": "2026-07", "kwh": 352, "amount_egp": 462.0}]
    assert raw["residents"] is None and raw["ev"]["usable_battery_kwh"] is None and raw["air_conditioners"] == []


# ---- Egyptian dataset ----
def test_egypt_dataset_contains_egyptian_normal_conditions():
    meta = json.loads((PROCESSED / "egypt_dataset.meta.json").read_text())
    for s in ("train", "val", "test"):
        sp = meta["splits"][s]
        assert sp["normal_under_load_v"]["p01"] < 210        # evening sag reaches ~200-210 V
        assert sp["normal_under_load_v"]["p01"] > 190        # brownouts (VA-Protector) not in normal data
        assert sp["sessions_summer_evening"] > 0 and sp["sessions_ramadan"] > 0


# ---- 6. anomaly v2 (EV-only, Egyptian normal) ----
def test_ev_only_rules_disable_over_limit_and_detect_frozen_nan_house():
    cfg = R.RuleConfig(house_rules=False)
    st = R.RuleState()
    flags = [R.step(cfg, st, 1, 1, 230.0, 16.0, 60.0, 0, 0.0, 0.0, 0.0, 1) for _ in range(6)]
    assert not any(f & R.OVER_LIMIT for f in flags)
    st = R.RuleState()
    flags = [R.step(R.RuleConfig(), st, 1, 1, 230.0, 16.0, math.nan, 0, 0.0, 0.0, 0.0, 1) for _ in range(3)]
    assert flags[-1] & R.DROPOUT_STALE                   # NaN house values compare equal


def test_v2_metrics_meet_limits():
    m = json.loads((MODELS / SHIPPED_ANOMALY_MODEL).read_text())
    r = json.loads((REPORTS / "anomaly_metrics_v2.json").read_text())
    assert m["rule_config"]["house_rules"] is False and m["sim_only_classes"] == ["over_limit"]
    assert m["size"]["flash_bytes_est"] <= 50_000 and m["size"]["ram_bytes_est"] <= 20_000
    after, before = r["after_v2"], r["before_run3_model_v1"]
    assert after["egypt_test_ev_only_REAL"]["fp_per_10h"] <= 1.0          # Run 3 limit
    assert after["uci_test_ev_only_REAL"]["fp_per_10h"] <= 1.0
    assert after["egypt_test_ev_only_REAL"]["fp_per_10h"] < before["egypt_test_ev_only_REAL"]["fp_per_10h"]
    assert all(v["within_tolerance"] for v in r["tolerance_check"].values())


# ---- 7. forecast vs baseline reproducible ----
def test_forecast_v2_vectors_reproduce():
    m = json.loads((MODELS / "forecast_v2.json").read_text())
    for v in json.loads((MODELS / "forecast_vectors_v2.json").read_text()):
        got = TFE.predict_shipped(m, v["daily"], v["year"], v["month"])
        assert got["predicted_kwh"] == pytest.approx(v["expected"]["predicted_kwh"], rel=1e-9)
        assert got["p_exceed"] == v["expected"]["p_exceed"]


def test_forecast_decision_is_honest():
    r = json.loads((REPORTS / "forecast_metrics_v2.json").read_text())
    u = r["uci_paris_real"]
    beats = (u["validation"]["mae_v2_climatology_kwh"] < u["validation"]["mae_naive_kwh"]
             and u["test"]["mae_v2_climatology_kwh"] < u["test"]["mae_naive_kwh"])
    assert r["shipped"] == ("weather" if beats else "naive")


def test_crossing_probability_monotonic_and_bounded():
    q = json.loads((MODELS / "forecast_v2.json").read_text())["rel_err_quantiles"]["10"]
    ps = [TFE.crossing_probability(600, 200, q, b) for b in (400, 550, 600, 650, 800)]
    assert all(0 <= p <= 1 for p in ps) and all(a >= b for a, b in zip(ps, ps[1:]))
    assert TFE.crossing_probability(600, 700, q, 650) == 1.0
