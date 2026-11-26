"""Run 4 Phase B — Open-Meteo weather client (free, no API key).

    python training/open_meteo.py                # Cairo archive 2021..2025 + 16-day forecast, Paris (UCI site) 2006..2010
    python training/open_meteo.py --offline      # use the cache only

Raw responses are cached in data/raw/open_meteo/<name>.json with a
<name>.json.meta.json provenance file (URL, parameters, download time, sha256).
Tests use recorded fixtures (tests/fixtures/open_meteo_*.json); no live calls.

Timestamps: the API is asked for UTC (timezone=GMT) and every value is
converted to Africa/Cairo with the IANA tz database (zoneinfo + tzdata).
Egypt observes DST again since 2023, so a fixed UTC offset is never used.
"""
from __future__ import annotations

import argparse
import json
import sys
from datetime import date, datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import RAW, now_iso, sha256, use_os_trust_store, write_meta  # noqa: E402

CACHE = RAW / "open_meteo"
ARCHIVE_URL = "https://archive-api.open-meteo.com/v1/archive"
FORECAST_URL = "https://api.open-meteo.com/v1/forecast"
CAIRO_TZ = ZoneInfo("Africa/Cairo")
LICENSE = "Open-Meteo data: CC BY 4.0 (https://open-meteo.com/en/license); ERA5 reanalysis (Copernicus)"
CITATION = ("Zippenfenig, P. (2023). Open-Meteo.com Weather API. Zenodo. https://doi.org/10.5281/zenodo.7970649; "
            "Hersbach, H. et al. (2023). ERA5 hourly data on single levels. Copernicus C3S CDS.")

# Default datasets (name -> request)
DATASETS = {
    "cairo_archive_2021_2025": dict(kind="archive", latitude=30.04, longitude=31.24,
                                    start_date="2021-01-01", end_date="2025-12-31"),
    "paris_sceaux_archive_2006_2010": dict(kind="archive", latitude=48.78, longitude=2.29,   # UCI household site
                                           start_date="2006-12-01", end_date="2010-11-30"),
    # Run 7: bill calibration (training/bill_calibration.py), last 12 months
    "cairo_archive_2025_11_2026_10": dict(kind="archive", latitude=30.04, longitude=31.24,
                                          start_date="2025-11-01", end_date="2026-10-24"),
    "cairo_forecast_16d": dict(kind="forecast", latitude=30.04, longitude=31.24, forecast_days=16),
}


def request_params(req: dict) -> tuple[str, dict]:
    p = {"latitude": req["latitude"], "longitude": req["longitude"], "hourly": "temperature_2m", "timezone": "GMT"}
    if req["kind"] == "archive":
        p.update(start_date=req["start_date"], end_date=req["end_date"])
        return ARCHIVE_URL, p
    p.update(forecast_days=req.get("forecast_days", 16))
    return FORECAST_URL, p


def fetch(name: str, req: dict, session=None) -> Path:
    """Downloads one dataset into the cache (overwrites) and writes provenance."""
    import requests

    use_os_trust_store()
    url, params = request_params(req)
    s = session or requests
    r = s.get(url, params=params, timeout=120)
    r.raise_for_status()
    body = r.json()
    if "hourly" not in body:
        raise RuntimeError(f"unexpected Open-Meteo response for {name}: {str(body)[:200]}")
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / f"{name}.json"
    path.write_text(json.dumps(body), encoding="utf-8")
    write_meta(path, {"source": "Open-Meteo", "url": url, "params": params, "downloaded": now_iso(),
                      "license": LICENSE, "citation": CITATION, "provenance": "PUBLIC-REAL:OPEN-METEO (ERA5 reanalysis / forecast)",
                      "transformations": "none (raw API response, timezone=GMT)"})
    return path


def parse(body: dict, tz: ZoneInfo = CAIRO_TZ) -> pd.DataFrame:
    """Raw response -> DataFrame[ts_utc, ts_local, temp_c] (hourly, tz-aware)."""
    if body.get("utc_offset_seconds", 0) != 0:
        raise ValueError("expected a GMT response (request with timezone=GMT)")
    h = body["hourly"]
    utc = pd.to_datetime(h["time"]).tz_localize("UTC")
    df = pd.DataFrame({"ts_utc": utc, "temp_c": pd.to_numeric(pd.Series(h["temperature_2m"]), errors="coerce")})
    df["ts_local"] = df["ts_utc"].dt.tz_convert(tz)
    return df


def load(name: str, tz: ZoneInfo = CAIRO_TZ, cache: Path = CACHE) -> pd.DataFrame:
    return parse(json.loads((cache / f"{name}.json").read_text(encoding="utf-8")), tz)


def cooling_degree_hours(temp_c: np.ndarray | pd.Series, base_c: float = 24.0) -> np.ndarray:
    """Per-hour cooling degree hours: max(0, T - base)."""
    return np.maximum(0.0, np.asarray(temp_c, dtype=float) - base_c)


def daily_weather(df: pd.DataFrame, base_c: float = 24.0, tz: ZoneInfo = CAIRO_TZ) -> pd.DataFrame:
    """Local-calendar-day aggregates: mean/max temperature, cooling degree hours and days."""
    d = df.copy()
    d["day"] = d["ts_utc"].dt.tz_convert(tz).dt.date
    d["cdh"] = cooling_degree_hours(d["temp_c"], base_c)
    g = d.groupby("day").agg(t_mean=("temp_c", "mean"), t_max=("temp_c", "max"), cdh=("cdh", "sum"), hours=("temp_c", "count"))
    g["cdd"] = g["cdh"] / 24.0
    g.index = pd.to_datetime(g.index)
    return g


def hourly_local_series(df: pd.DataFrame) -> pd.Series:
    """Temperature indexed by naive local wall-clock time (for minute interpolation in the load model).
    Duplicate wall-clock hours at the DST fall-back are averaged; the skipped spring hour is interpolated."""
    s = pd.Series(df["temp_c"].to_numpy(), index=df["ts_local"].dt.tz_localize(None))
    s = s.groupby(level=0).mean().sort_index()
    full = pd.date_range(s.index[0], s.index[-1], freq="h")
    return s.reindex(full).interpolate(limit=3)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--offline", action="store_true")
    a = ap.parse_args()
    for name, req in DATASETS.items():
        path = CACHE / f"{name}.json"
        if not a.offline:
            try:
                path = fetch(name, req)
                print(f"[open-meteo] {name}: downloaded {path.stat().st_size} B sha256 {sha256(path)[:12]}")
            except Exception as e:  # noqa: BLE001 - report and continue with the cache
                print(f"[open-meteo] {name}: download FAILED ({e}); using cache if present")
        if path.exists():
            df = load(name)
            print(f"  {len(df)} h, {df['ts_local'].iloc[0]} .. {df['ts_local'].iloc[-1]}, "
                  f"T {df['temp_c'].min():.1f}..{df['temp_c'].max():.1f} C, missing {int(df['temp_c'].isna().sum())}")


if __name__ == "__main__":
    main()
