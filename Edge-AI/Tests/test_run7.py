"""Run 7: tariff tables + July 2026 bill, bill calibration output, one approx label,
firmware STOP gate (static)."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "training"))
import egypt_load as EL  # noqa: E402
import egypt_tariff as T  # noqa: E402

FW = ROOT.parent / "firmware" / "smartcharge_wallbox" / "src"


def test_july_bill_reproduces_462():
    b = T.bill("2026-07", 352)
    assert b["table"] == "PRE_AUG_2026"
    assert b["energy_egp"] == 426.4 and b["fixed_egp"] == 35.6 and b["total_egp"] == 462.0
    assert T.fixed_charges_from_bill("2026-07", 352, 462.0) == 35.6


def test_tables_and_segmented_rule():
    assert T.table_for("2026-07") == T.PRE_AUG_2026 and T.table_for("2026-08") == T.CURRENT_APPROX
    assert abs(T.energy_charge(100, T.PRE_AUG_2026) - (50 * 0.68 + 50 * 0.78)) < 1e-9
    assert abs(T.energy_charge(650, T.CURRENT_APPROX) - (200 * 1.00 + 150 * 1.73 + 300 * 2.18)) < 1e-9
    assert abs(T.energy_charge(651, T.CURRENT_APPROX) - 651 * 2.35) < 1e-9
    assert abs(T.energy_charge(1001, T.CURRENT_APPROX) - 1001 * 2.89) < 1e-9
    assert abs(T.energy_charge(700, T.PRE_AUG_2026) - 700 * 2.10) < 1e-9


def test_approx_months_stored_separately_from_real_bills():
    approx = json.loads((ROOT / "config" / "egypt_monthly_kwh_approx.json").read_text(encoding="utf-8"))
    prof = json.loads(EL.PROFILE_PATH.read_text(encoding="utf-8"))
    assert approx["label"] == "≈ Approx." and approx["label_ar"] == "تقريباً"
    months = {m["month"]: m["kwh"] for m in approx["months"]}
    assert len(months) == 12 and months["2026-07"] == 352.0
    assert len(prof["monthly_bills"]) == 1, "modeled months never written into the real bills"
    assert months["2026-08"] > months["2026-01"], "summer (AC) above winter"
    rep = json.loads((ROOT / "reports" / "bill_calibration_run7.json").read_text(encoding="utf-8"))
    assert rep["bill_check"]["total_egp"] == 462.0 and rep["bill_check"]["error_egp"] == 0
    dart = (ROOT.parent / "smartcharge" / "lib" / "egypt" / "approx_monthly_kwh.dart").read_text(encoding="utf-8")
    for m, k in months.items():
        assert f"'{m}': {k:.1f}" in dart


def test_one_approx_label_for_defaults():
    assert EL.LABEL_DEFAULT == "≈ Approx."
    prof = EL.load_profile()
    assert prof.labels["residents"] == "≈ Approx."
    assert prof.labels["ev.usable_battery_kwh"] == "≈ Approx." and prof.values["ev"]["usable_battery_kwh"] == 40.0
    for name in ("forecast_v1.json", "forecast_v2.json"):
        m = json.loads((ROOT / "models" / name).read_text(encoding="utf-8"))
        assert m["labels"][0] == "≈ Approx." and "ESTIMATE" not in m["labels"]


def test_firmware_stop_always_accepted_static():
    link = (FW / "core" / "CommLink.h").read_text(encoding="utf-8")
    ctl = (FW / "core" / "WallboxController.cpp").read_text(encoding="utf-8")
    assert 'isSafeStopCommand' in link and '"STOP_CHARGING"' in link and '"/api/charging/stop"' in link
    assert "remoteCommandsAllowed() || isSafeStopCommand(cmd)" in link
    assert "link_.remoteCommandAllowed(cmd)" in ctl
    # START is not in the safe list
    body = link[link.index("inline bool isSafeStopCommand"):link.index("enum LinkChannel")]
    assert "START" not in body and "RESUME" not in body and "SET_CONFIG" not in body
