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


# ---------------------------------------------------------------- calibration / ZMPT / soak

import cal_current  # noqa: E402
import soak_logger  # noqa: E402
import zmpt_check  # noqa: E402


def test_cal_current_factor_and_plausibility():
    # 9.0 A on a 100 A/V CT = 90 mV at the pin
    assert abs(cal_current.proposed_factor([90.0, 90.5, 89.5], 9.0) - 100.0) < 0.01
    assert cal_current.plausible_factor(100.0) and cal_current.plausible_factor(55.0)
    assert not cal_current.plausible_factor(30.0) and not cal_current.plausible_factor(200.0)


def test_cal_current_noise_from_real_thr_line():
    assert cal_current.noise_from_thr(real("cal_noise_after_wiring_fix.txt")) == 24.28
    assert cal_current.noise_from_thr("[cal] thresholds: … measured noise V nan mV, I nan mV") is None


def test_cal_current_rows_real():
    rows = cal_current.current_rows(real("cal_noise_after_wiring_fix.txt"))
    assert rows and all(r["channel"] == "I_car" for r in rows)


def _vline(v, state="OK"):
    return (f"[meter] V       GPIO35 OK                     state {state:<21} min   1100 max   2400 mean  1765.0 mV  "
            f"ac  {v / 840.2 * 1000:6.2f} mV rms ->   {v:6.2f} V  factor 840.200 (REFERENCE)\n")


def test_zmpt_check_pass_fail_nodata():
    rows = zmpt_check.voltage_rows("".join(_vline(v) for v in (229.8, 230.1, 230.4, 229.9, 230.2)))
    assert zmpt_check.check(rows, 230.0)["verdict"] == "PASS"
    assert zmpt_check.check(rows, 225.0)["verdict"] == "FAIL"           # +2.2 %
    off = zmpt_check.voltage_rows(real("post_snapshot.txt"))           # real: mains off -> NO_AC
    assert zmpt_check.check(off, 230.0)["verdict"] == "NO_DATA"


def test_soak_row_from_real_telemetry():
    t = bc.parse_telemetry(real("post_snapshot.txt"))
    r = soak_logger.row_from_telemetry(t, "21:00:00")
    assert r["state"] == "GRID_OFF" and r["coil_out"] == "OFF" and r["relay_block"] == "HW_DISABLED"
    assert r["v_state"] == "NO_AC" and r["voltage_v"] == 0


def test_soak_summary():
    base = {"time": "", "uptime_s": 1, "contactor": "CLOSED", "grid": True, "power_factor": 0.99, "frequency_hz": 50.0,
            "coil_out": "ON", "relay_block": "NONE", "v_state": "OK", "i_state": "OK", "below_noise_floor": False}
    rows = [dict(base, state="CHARGING", voltage_v=230, current_a=9.0, power_w=2070, energy_wh=1000 + 11.5 * k, faults="")
            for k in range(180)]
    s = soak_logger.summarize(rows)
    assert s["verdict"] == "PASS" and s["samples"] == 180 and abs(s["energy_kwh_delta"] - 2.0585) < 1e-3
    rows[50]["faults"] = "OVERCURRENT"
    assert soak_logger.summarize(rows)["verdict"] == "FAIL"
    assert "OVERCURRENT" in soak_logger.markdown(soak_logger.summarize(rows), "test")


def test_house_ct_rows_are_parsed():
    line = ("[meter] I_house GPIO36 OK                     state OK                    min   1600 max   1720 mean  1660.0 mV  "
            "ac  150.00 mV rms ->    15.00 A  factor 100.000 (REFERENCE)\n")
    rows = cal_current.current_rows(line, "i2")
    assert len(rows) == 1 and rows[0]["pin"] == 36 and rows[0]["value"] == 15.0
    assert cal_current.current_rows(line, "i1") == []
