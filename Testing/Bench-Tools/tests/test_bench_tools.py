"""Unit tests for the bench-script parsers, using REAL console output captured from
the ESP32 (tests/fixtures, copied from firmware/test_results/flash_1.7.0_20261126). No serial port needed.
  cd firmware/tools && python -m pytest -q tests
"""
import math
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import bench_common as bc  # noqa: E402

REAL = HERE / "fixtures"  # real ESP32 console output (2026-11-26/27), private lines removed


def real(name: str) -> str:
    return (REAL / name).read_text(encoding="utf-8", errors="replace")


def test_parse_noise_from_real_capture():
    n = bc.parse_noise(real("cal_noise_after_wiring_fix.txt"))
    assert n == {"windows": 120, "v_mv": 13.83, "v_max_mv": 50.34, "v_volts": 11.6,
                 "i_mv": 24.28, "i_max_mv": 88.81, "i_amps": 2.43}


def test_noise_verdict_against_4_mv():
    n = bc.parse_noise(real("cal_noise_after_wiring_fix.txt"))
    ok, text = bc.noise_verdict(n)
    assert not ok and "FAIL" in text and "24.28" in text
    ok, text = bc.noise_verdict({**n, "i_mv": 3.9})
    assert ok and "PASS" in text
    assert bc.noise_verdict({**n, "i_mv": 4.0})[0]  # limit is inclusive


def test_parse_noise_none_when_absent():
    assert bc.parse_noise("[meter] nothing here") is None


def test_parse_meter_real_lines():
    rows = bc.parse_meter(real("cal_noise_after_wiring_fix.txt"))
    v = [r for r in rows if r["channel"] == "V"]
    i = [r for r in rows if r["channel"] == "I_car"]
    assert len(v) >= 3 and len(i) >= 3
    assert v[0]["pin"] == 35 and v[0]["state"] == "NO_AC" and v[0]["factor"] == 840.2 and v[0]["cal"] == "REFERENCE"
    assert i[0]["pin"] == 34 and i[0]["unit"] == "A" and i[0]["cal"] == "NOMINAL"
    assert 1600 < i[0]["mean_mv"] < 1700


def test_parse_meter_fault_state():
    rows = bc.parse_meter(real("a7_unplugged.txt"))
    i = [r for r in rows if r["channel"] == "I_car"]
    assert i and i[0]["state"] == "MIDPOINT_OUT_OF_RANGE" and i[0]["mean_mv"] < 1000


def test_parse_telemetry_real_status():
    t = bc.parse_telemetry(real("post_snapshot.txt"))
    assert t["device"]["fw"] == "1.7.0"
    assert t["device"]["hw"]["relay"] == "DISABLED"
    assert t["power"]["gridMeasured"] is True


def test_pct_error():
    assert math.isclose(bc.pct_error(232.3, 230.0), 1.0, rel_tol=1e-3)
    assert math.isclose(bc.pct_error(9.5, 10.0), -5.0)

