"""Phase J 5: feature / rule / detector parity, firmware C++ vs Python mirror.

Builds firmware/test/test_anomaly natively (g++) and runs its --parity mode on
identical test-split frames. Tolerance for float features: |c - py| <= 1e-3 + 1e-4 |py|
(C stores frames and features as float32; Python uses float64). Rule flags and
the detector decision must be identical on >= 99.9 % of frames.
"""
import json
import shutil
import subprocess

import numpy as np
import pandas as pd
import pytest

import detector as D
import rules as R
from common import MODELS, ROOT, SHIPPED_ANOMALY_MODEL

FW = ROOT.parent / "firmware"
SRC = FW / "smartcharge_wallbox" / "src"


@pytest.fixture(scope="module")
def binary(tmp_path_factory):
    if not shutil.which("g++"):
        pytest.skip("g++ not available")
    out = tmp_path_factory.mktemp("bin") / "t.exe"
    cmd = ["g++", "-std=c++14", "-O2", "-I", str(SRC), str(FW / "test" / "test_anomaly" / "test_anomaly.cpp"),
           *(str(SRC / "anomaly" / f) for f in ("AnomalyFeatures.cpp", "AnomalyDetector.cpp", "AnomalyDataSource.cpp")),
           "-o", str(out)]
    subprocess.run(cmd, check=True)
    return out


def test_c_python_parity(binary, splits, tmp_path):
    te = splits["test"]
    eps = json.loads((ROOT / "data" / "processed" / "labeled_dataset.meta.json").read_text())["splits"]["test"]["episodes"]
    anomalous = sorted({e["session"] for e in eps})[:6]
    clean = [s for s in te["session_id"].unique() if s not in {e["session"] for e in eps}][:2]
    fr = te[te["session_id"].isin(anomalous + clean)].reset_index(drop=True)
    cols = ["session_id", "valid", "contactor", "v", "i_ev", "i_house", "p", "s", "saturated"]
    # Feed both sides the float32 values the firmware would hold.
    for c in ("v", "i_ev", "i_house", "p", "s"):
        fr[c] = fr[c].astype(np.float32).astype(np.float64)
    inp, out = tmp_path / "in.csv", tmp_path / "out.csv"
    fr[cols].to_csv(inp, index=False, float_format="%.9g")
    subprocess.run([str(binary), "--parity", str(inp), str(out)], check=True)
    c = pd.read_csv(out)
    m = json.loads((MODELS / SHIPPED_ANOMALY_MODEL).read_text())
    py = D.run(fr[cols], m, R.RuleConfig(**{**m["rule_config"], "house_rules": True}))  # C test uses RuleConfig() defaults
    assert len(c) == len(py) > 20000
    for col in ("std_i10", "range_i10", "rstd_i10", "vstd10", "slope_vi10", "itrend60", "pf"):
        a, b = c[col].to_numpy(), py[col].to_numpy()
        bad = np.abs(a - b) > 1e-3 + 1e-4 * np.abs(b)
        assert bad.mean() < 1e-3, f"{col}: {bad.sum()} frames outside tolerance (max err {np.max(np.abs(a - b)):.3g})"
    for col in ("ready10", "ready60", "under_load", "flags", "anomalous", "cls"):
        same = (c[col].to_numpy() == py[col].to_numpy()).mean()
        assert same >= 0.999, f"{col}: only {same:.5f} identical"
    s_ok = np.abs(c["score"] - py["score"]) <= 1e-3 * np.maximum(1, np.abs(py["score"]))
    assert s_ok.mean() >= 0.999


def test_native_unit_tests_pass(binary):
    r = subprocess.run([str(binary), str(ROOT / "reports" / "sim_stream_expected.csv")], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout[-2000:]
    assert "FAIL" not in r.stdout
