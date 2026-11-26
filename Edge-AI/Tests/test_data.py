"""Phase J 1-4: downloads, missing values, resampling, splits, labels, metadata, seeds."""
import json

import numpy as np
import pandas as pd

import build_dataset as B
import download_datasets as DL
import prepare_uci as P
from common import CLASSES, PROCESSED, RAW, read_meta, sha256


# ---- 1. download reproducible, checksums + provenance/license metadata ----
def test_checksums_pinned_and_match():
    sums = json.loads((RAW / "CHECKSUMS.json").read_text())
    assert {"uci_household_power.zip", "household_power_consumption.txt"} <= set(sums)
    assert DL.verify()


def test_raw_and_processed_metadata_complete():
    for f in (RAW / "uci_household_power.zip", RAW / "household_power_consumption.txt",
              PROCESSED / "uci_clean_1min.csv.gz", PROCESSED / "uci_daily_kwh.csv"):
        m = read_meta(f)
        for k in ("source", "url", "license", "citation", "sha256", "transformations"):
            assert m.get(k), (f.name, k)
        assert m["license"] == "CC BY 4.0"
        assert "10.24432/C58K54" in m["citation"]
        assert m["sha256"] == sha256(f), f"{f.name} changed after its metadata was written"


def test_acn_status_recorded_honestly():
    st = json.loads((RAW / "download_status.json").read_text())
    assert st["acn"]["status"] in ("OK", "BLOCKED")
    meta = json.loads((PROCESSED / "labeled_dataset.meta.json").read_text())
    if st["acn"]["status"] == "BLOCKED":
        assert "SYNTHETIC" in meta["provenance"]["ev_session_shape"]


def test_missing_value_stats_match_source():
    m = read_meta(PROCESSED / "uci_clean_1min.csv.gz")["missing_value_stats"]
    assert 1.2 <= m["missing_pct"] <= 1.3          # UCI documents ~1.25 % missing
    assert m["interpolated_minutes"] + m["dropped_minutes_long_gaps"] == m["missing_minutes"]


# ---- 2. missing-value handling and resampling ----
def _raw(values):
    ts = pd.date_range("2008-01-01", periods=len(values), freq="1min")
    df = pd.DataFrame({"p_kw": values, "q_kvar": 0.1, "v": 240.0, "i_a": np.array(values) * 4.0}, index=ts)
    df.index.name = "ts"
    return df


def test_short_gaps_interpolated_long_gaps_dropped():
    v = [1.0] * 5 + [np.nan] * 3 + [4.0] * 5 + [np.nan] * 10 + [2.0] * 5
    out, st = P.clean(_raw(v))
    assert out["interpolated"].iloc[5:8].tolist() == [1, 1, 1]
    assert np.allclose(out["p_kw"].iloc[5:8], [1.75, 2.5, 3.25])
    assert out["valid"].iloc[13:23].sum() == 0 and out["p_kw"].iloc[13:23].isna().all()
    assert st["interpolated_minutes"] == 3 and st["dropped_minutes_long_gaps"] == 10


def test_absent_rows_are_missing_minutes():
    df = _raw([1.0] * 10).drop(index=pd.Timestamp("2008-01-01 00:04"))
    out, st = P.clean(df)
    assert len(out) == 10 and st["missing_minutes"] == 1 and out["interpolated"].iloc[4] == 1


def test_daily_coverage_rule():
    ts = pd.date_range("2008-01-01", periods=4 * 1440, freq="1min")
    out = pd.DataFrame({"p_kw": 1.0, "valid": 1}, index=ts)
    out.iloc[1440:1440 + 200, out.columns.get_loc("valid")] = 0     # day 2: 86 % coverage
    d = P.daily(out)
    assert d["valid"].tolist() == [0, 0, 1, 0]                       # first/last partial days invalid
    assert np.isclose(d["kwh"].iloc[2], 24.0)


def test_minute_to_second_resampling():
    x = np.array([10.0, 20.0, 40.0])
    s = B.minute_to_seconds(x, 180)
    assert s[30] == 10.0 and s[90] == 20.0 and s[150] == 40.0     # minute centres
    assert np.isclose(s[60], 15.0)                                   # linear in between
    assert s[0] == 10.0 and s[179] == 40.0                           # held at the edges
    assert np.allclose(B.minute_to_seconds(np.full(5, 3.3), 300), 3.3)


# ---- 3. no leakage between splits ----
def test_splits_disjoint_in_time_and_sessions(splits):
    rng = {s: (pd.to_datetime(d["uci_ts"]).min(), pd.to_datetime(d["uci_ts"]).max()) for s, d in splits.items()}
    assert rng["train"][1] < rng["val"][0] and rng["val"][1] < rng["test"][0]
    ids = [set(d["session_id"]) for d in splits.values()]
    assert not (ids[0] & ids[1]) and not (ids[0] & ids[2]) and not (ids[1] & ids[2])
    for s, d in splits.items():
        assert (d["split"] == s).all()
        assert d["session_id"].str.startswith(s + "-").all()


def test_no_uci_minute_reused_within_split(splits):
    for d in splits.values():
        spans = d.groupby("session_id")["uci_ts"].agg(["min", "max"]).sort_values("min")
        assert (spans["min"].iloc[1:].to_numpy() > spans["max"].iloc[:-1].to_numpy()).all()


# ---- 4. labels, metadata, seed reproducibility ----
def test_labels_and_provenance(splits):
    for d in splits.values():
        assert set(d["label"]) <= set(CLASSES)
        assert (d["prov_house"] == "PUBLIC-REAL:UCI-235").all()
        assert (d["prov_ev"] == "SYNTHETIC").all()
        an = d["label"] != "normal"
        assert (d.loc[an, "prov_anomaly"] == "SYNTHETIC").all()
    allc = set(pd.concat(splits.values())["label"])
    assert allc == set(CLASSES), "every class present"


def test_metadata_fields():
    m = json.loads((PROCESSED / "labeled_dataset.meta.json").read_text())
    for k in ("generator_version", "seed", "provenance", "transformations", "splits", "classes"):
        assert k in m
    for s in m["splits"].values():
        assert sha256(PROCESSED / s["file"]) == s["sha256"]
        assert s["episodes"]


def test_seed_reproducibility(tmp_path):
    uci = B.load_uci()
    a = B.build(seed=11, scale=0.05, out_dir=tmp_path / "a", uci=uci) if (tmp_path / "a").mkdir() is None else None
    b = B.build(seed=11, scale=0.05, out_dir=tmp_path / "b", uci=uci) if (tmp_path / "b").mkdir() is None else None
    c = B.build(seed=12, scale=0.05, out_dir=tmp_path / "c", uci=uci) if (tmp_path / "c").mkdir() is None else None
    for s in ("train", "val", "test"):
        pd.testing.assert_frame_equal(a[s], b[s])
        assert sha256(tmp_path / "a" / f"labeled_{s}.csv.gz") == sha256(tmp_path / "b" / f"labeled_{s}.csv.gz")
        assert not a[s]["uci_ts"].equals(c[s]["uci_ts"])
