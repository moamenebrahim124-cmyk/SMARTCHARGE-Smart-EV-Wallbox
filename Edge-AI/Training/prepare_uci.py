"""Phase B1 — clean the UCI household data.

Outputs (data/processed/):
  uci_clean_1min.csv.gz   full 1-minute grid Dec 2006 - Nov 2010
      columns: ts, p_kw, q_kvar, v, i_a, interpolated (0/1), valid (0/1)
  uci_daily_kwh.csv       date, kwh, coverage, valid

Missing-value policy (~1.25 % of rows are '?' in the source):
  * The index is re-gridded to every minute, so rows absent from the file are
    treated exactly like '?' rows.
  * Gaps of <= MAX_INTERP_MIN consecutive minutes are linearly interpolated and
    flagged interpolated=1 (still PUBLIC-REAL, transformation recorded).
  * Longer gaps stay NaN with valid=0; session builders never draw from them.
  * Daily kWh = mean active power over the valid minutes x 24 h, only for days
    with coverage >= MIN_DAY_COVERAGE (else valid=0, excluded from training).
"""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import PROCESSED, RAW, now_iso, read_meta, write_meta  # noqa: E402

MAX_INTERP_MIN = 5
MIN_DAY_COVERAGE = 0.9
CLEAN = PROCESSED / "uci_clean_1min.csv.gz"
DAILY = PROCESSED / "uci_daily_kwh.csv"


def load_raw(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path, sep=";", na_values=["?"], low_memory=False,
                     dtype={"Date": str, "Time": str})
    df["ts"] = pd.to_datetime(df["Date"] + " " + df["Time"], format="%d/%m/%Y %H:%M:%S")
    df = df.rename(columns={"Global_active_power": "p_kw", "Global_reactive_power": "q_kvar",
                            "Voltage": "v", "Global_intensity": "i_a"})
    return df[["ts", "p_kw", "q_kvar", "v", "i_a"]].set_index("ts").sort_index()


def clean(df: pd.DataFrame) -> tuple[pd.DataFrame, dict]:
    df = df[~df.index.duplicated(keep="first")]
    grid = pd.date_range(df.index.min(), df.index.max(), freq="1min")
    raw_rows = len(df)
    df = df.reindex(grid)
    missing = df["p_kw"].isna() | df["v"].isna() | df["i_a"].isna()
    # Length of each NaN run.
    run_id = (missing != missing.shift()).cumsum()
    run_len = missing.groupby(run_id).transform("sum")
    short = missing & (run_len <= MAX_INTERP_MIN)
    cols = ["p_kw", "q_kvar", "v", "i_a"]
    interp = df[cols].interpolate(method="linear", limit_area="inside")
    out = df[cols].copy()
    out.loc[short, cols] = interp.loc[short, cols]
    out["interpolated"] = short.astype(np.int8)
    out["valid"] = (~out[["p_kw", "v", "i_a"]].isna().any(axis=1)).astype(np.int8)
    out.index.name = "ts"
    stats = {
        "rows_in_file": int(raw_rows),
        "rows_on_minute_grid": int(len(out)),
        "missing_minutes": int(missing.sum()),
        "missing_pct": round(100.0 * float(missing.mean()), 3),
        "interpolated_minutes": int(short.sum()),
        "dropped_minutes_long_gaps": int((missing & ~short).sum()),
    }
    return out, stats


def daily(out: pd.DataFrame) -> pd.DataFrame:
    g = out["p_kw"].where(out["valid"] == 1)
    d = pd.DataFrame({
        "mean_kw": g.resample("1D").mean(),
        "coverage": out["valid"].resample("1D").mean(),
    })
    d["kwh"] = d["mean_kw"] * 24.0
    d["valid"] = (d["coverage"] >= MIN_DAY_COVERAGE).astype(np.int8)
    # Partial first/last day of the dataset are not full days.
    d.loc[d.index.min(), "valid"] = 0
    d.loc[d.index.max(), "valid"] = 0
    d.index.name = "date"
    return d[["kwh", "coverage", "valid"]]


def main() -> None:
    PROCESSED.mkdir(parents=True, exist_ok=True)
    src = RAW / "household_power_consumption.txt"
    src_meta = read_meta(src)
    out, stats = clean(load_raw(src))
    out.reset_index().to_csv(CLEAN, index=False, float_format="%.4f", date_format="%Y-%m-%d %H:%M:%S",
                            compression={"method": "gzip", "mtime": 0})
    d = daily(out)
    d.reset_index().to_csv(DAILY, index=False, float_format="%.4f", date_format="%Y-%m-%d")
    base = {k: src_meta[k] for k in ("source", "url", "doi", "license", "citation")}
    base["provenance"] = "PUBLIC-REAL:UCI-235"
    base["derived_from"] = {"file": src.name, "sha256": src_meta["sha256"]}
    base["created"] = now_iso()
    write_meta(CLEAN, {**base, "missing_value_stats": stats, "transformations": [
        "parsed Date+Time (dd/mm/yyyy HH:MM:SS, local time, no DST handling in source)",
        "'?' -> NaN; re-gridded to every minute (absent rows = missing)",
        f"NaN runs <= {MAX_INTERP_MIN} min linearly interpolated (interpolated=1)",
        "longer NaN runs kept NaN (valid=0), never used",
        "columns renamed: Global_active_power->p_kw, Global_reactive_power->q_kvar, Voltage->v, Global_intensity->i_a",
        "sub-metering columns dropped (not used)",
    ]})
    write_meta(DAILY, {**base, "days": int(len(d)), "valid_days": int(d["valid"].sum()), "transformations": [
        f"daily kWh = mean(p_kw over valid minutes) x 24, valid if coverage >= {MIN_DAY_COVERAGE}",
        "first and last (partial) days marked invalid",
    ]})
    print(stats, "valid days", int(d["valid"].sum()))


if __name__ == "__main__":
    main()
