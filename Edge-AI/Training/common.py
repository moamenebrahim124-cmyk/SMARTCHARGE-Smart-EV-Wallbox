"""Shared constants and helpers for the SmartCharge edge-AI pipeline (Run 3).

Electrical constants mirror the Run 1 Simulator (smartcharge/lib/simulator/
sim_config.dart, virtual_wallbox.dart) and the firmware (src/config.h), so the
labeled data, the app Simulator and the ESP32 module describe the same box.
"""
from __future__ import annotations

import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]          # D:\app\edge_ai
RAW = ROOT / "data" / "raw"
PROCESSED = ROOT / "data" / "processed"
MODELS = ROOT / "models"
REPORTS = ROOT / "reports"
FIRMWARE_SRC = ROOT.parent / "firmware" / "smartcharge_wallbox" / "src"

GENERATOR_VERSION = "run3-dataset-1.0.0"
SEED = 20261027

# Installation (authoritative project facts).
NOMINAL_V = 230.0
MAINS_HZ = 50.0
CHARGER_SETTINGS_A = (16.0, 20.0)      # Mode 2 portable charger, set by hand
OC_PROTECTOR_A = 22.0                 # VA-Protector over-current trip
OV_PROTECTOR_V = 250.0
UV_PROTECTOR_V = 190.0
HOUSE_LIMIT_A = 40.0                  # firmware cfg::kDefaultHouseLimitA
SUPPLY_RESISTANCE_OHM = 0.09          # Simulator: V = source - (house + EV) * R
SAMPLE_RATE_HZ = 4000.0               # firmware cfg::kSampleIntervalUs = 250
WINDOW_SAMPLES = 800                  # firmware 200 ms metering window
ADC_CHANNEL_SKEW_US = 33.0            # sequential ADC1 conversions V -> I_ev -> I_house (see FEATURES.md)

PROVENANCE_PUBLIC_UCI = "PUBLIC-REAL:UCI-235"
PROVENANCE_PUBLIC_ACN = "PUBLIC-REAL:ACN-Data"
PROVENANCE_SYNTHETIC = "SYNTHETIC"

# Model exported to the firmware / app (Run 4: EV-only, Egyptian conditions). v1 stays for Run 3 reproduction.
SHIPPED_ANOMALY_MODEL = "anomaly_model_v2.json"

CLASSES = [
    "normal",
    "current_fluctuation",
    "voltage_sag_under_load",
    "overcurrent_creep",
    "current_while_off",
    "implausible_values",
    "dropout_stale",
    "over_limit",
]
ML_CLASSES = ["current_fluctuation", "voltage_sag_under_load", "overcurrent_creep"]
RULE_CLASSES = ["current_while_off", "implausible_values", "dropout_stale", "over_limit"]


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def write_meta(data_path: Path, meta: dict) -> Path:
    """Writes <file>.meta.json next to a data file (provenance + checksum)."""
    meta = dict(meta)
    if data_path.exists():
        meta.setdefault("sha256", sha256(data_path))
        meta.setdefault("bytes", data_path.stat().st_size)
    meta.setdefault("file", data_path.name)
    p = data_path.with_name(data_path.name + ".meta.json")
    p.write_text(json.dumps(meta, indent=2, sort_keys=True), encoding="utf-8")
    return p


def read_meta(data_path: Path) -> dict:
    return json.loads(data_path.with_name(data_path.name + ".meta.json").read_text(encoding="utf-8"))


def use_os_trust_store() -> None:
    """Verify TLS with the operating system's certificate store (Windows' store
    is current; the CA bundle shipped with this Python is not). Verification is
    never disabled."""
    try:
        import truststore  # type: ignore

        truststore.inject_into_ssl()
    except ImportError:
        pass


def env_flag(name: str) -> bool:
    return os.environ.get(name, "").lower() in ("1", "true", "yes")
