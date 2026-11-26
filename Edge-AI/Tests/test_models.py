"""Phase J 7-9 (+11, 12 static checks): ML reproducibility and thresholds, FP rate on
long held-out normal data, forecast MAE, firmware module safety properties."""
import json
import os

import numpy as np
import pytest

import detector as D
import train_anomaly as T
import train_forecast as TF
from common import FIRMWARE_SRC, MODELS, PROCESSED, REPORTS

MODEL = json.loads((MODELS / "anomaly_model_v1.json").read_text())
METRICS = json.loads((REPORTS / "anomaly_metrics.json").read_text())


# ---- 7. ML metrics thresholds reproducible from seed ----
def test_model_budget_and_selection():
    assert MODEL["size"]["flash_bytes_est"] <= 50_000 and MODEL["size"]["ram_bytes_est"] <= 20_000
    assert MODEL["seed"] == 20261027 and MODEL["label"] == "MODEL: PUBLIC+SYNTHETIC DATA"
    shipped = METRICS["test"]["shipped_ml_plus_all_rules"]
    assert shipped["fp_per_10h_normal_frames"] <= 1.0
    for c in ("current_fluctuation", "voltage_sag_under_load", "overcurrent_creep"):
        assert shipped["episode_detection"][c]["rate"] >= 0.8, c


def test_kmeans_deterministic():
    rng = np.random.default_rng(0)
    z = rng.normal(size=(3000, 4))
    a, b = T.train_kmeans(z, 4), T.train_kmeans(z, 4)
    # Same seed -> same model up to float summation order (multithreaded BLAS/OpenMP): ~1e-16.
    assert np.allclose(a["centroids"], b["centroids"], rtol=0, atol=1e-9)


@pytest.mark.skipif(not os.environ.get("EDGE_AI_SLOW"), reason="full retrain (~1-2 min): set EDGE_AI_SLOW=1")
def test_full_retrain_reproduces_model(tmp_path, monkeypatch):
    monkeypatch.setattr(T, "MODELS", tmp_path)
    monkeypatch.setattr(T, "REPORTS", tmp_path)
    T.main()
    new = json.loads((tmp_path / "anomaly_model_v1.json").read_text())
    for k in ("tree", "name", "n_consec", "warmup_s"):
        assert new.get(k) == MODEL.get(k), k
    for k in ("centroids", "mean", "std", "s0"):
        assert np.allclose(new[k], MODEL[k], rtol=1e-9, atol=1e-9), k
    assert new["threshold"] == pytest.approx(MODEL["threshold"], rel=1e-6)


# ---- 8. false-positive rate on long held-out real-derived normal sessions ----
def test_false_positive_rate_on_clean_test_sessions(splits):
    te = splits["test"]
    clean = te.groupby("session_id")["label"].transform(lambda s: (s == "normal").all())
    fr = te[clean].reset_index(drop=True)
    hours = len(fr) / 3600
    assert hours >= 50, "need a long held-out normal set"
    out = D.run(fr, MODEL)
    alarms = D.alarms(out["anomalous"].to_numpy().astype(bool), fr["session_id"].to_numpy(), MODEL["n_consec"]).sum()
    rate = 10 * alarms / hours
    print(f"clean held-out normal: {hours:.1f} h, {alarms} alarms, {rate:.2f} per 10 h")
    assert rate <= 1.0


# ---- 9. forecast MAE on held-out period ----
def test_forecast_mae_reproducible():
    m = json.loads((MODELS / "forecast_v1.json").read_text())
    s = TF.load(PROCESSED / "uci_daily_kwh.csv")
    te = TF.full_months(s, "2010-01", "2010-10")
    ev = TF.evaluate(m, te)
    saved = json.loads((REPORTS / "forecast_metrics_v1.json").read_text())["test_heldout"]
    assert ev["mae_model_kwh"] == pytest.approx(saved["mae_model_kwh"])
    assert ev["months"] == saved["months"] >= 6
    assert m["labels"] == ["≈ Approx.", "TRAINED ON PUBLIC DATA (UCI)"]  # Run 7 label (was ESTIMATE)
    p = TF.predict(m, [10.0] * 5, 2026, 10)
    assert p["low_kwh"] <= p["predicted_kwh"] <= p["high_kwh"]


# ---- 11 / 12. firmware module: advisory, auto-pause off, no hardware path ----
def test_firmware_module_has_no_hardware_path():
    portable = ["AnomalyTypes.h", "AnomalyFeatures.h", "AnomalyFeatures.cpp", "AnomalyRules.h", "AnomalyDetector.h",
                "AnomalyDetector.cpp", "AnomalyPolicy.h", "AnomalyDataSource.h", "AnomalyDataSource.cpp"]
    banned = ["digitalWrite", "pinMode", "gpio_", "RelayController", "RelayDrivenContactor", "ContactorController",
              "WallboxController", "relay", "Arduino.h"]
    for f in portable + ["AnomalyTask.h", "AnomalyTask.cpp"]:
        src = (FIRMWARE_SRC / "anomaly" / f).read_text(encoding="utf-8")
        code = "\n".join(l.split("//")[0] for l in src.splitlines())  # ignore comments
        for b in banned:
            if f.startswith("AnomalyTask") and b == "Arduino.h":
                continue
            assert b not in code, f"{f} contains {b}"


def test_auto_pause_off_by_default_and_only_via_state_machine():
    pol = (FIRMWARE_SRC / "anomaly" / "AnomalyPolicy.h").read_text(encoding="utf-8")
    assert "#define ANOMALY_AUTO_PAUSE 0" in pol
    ino = (FIRMWARE_SRC.parent / "smartcharge_wallbox.ino").read_text(encoding="utf-8")
    hook = ino[ino.index("if (anomalyAi.takePauseRequest())"):][:200]
    assert "wallbox.pauseCharging()" in hook and "relay" not in hook
    assert ino.count("takePauseRequest") == 1
