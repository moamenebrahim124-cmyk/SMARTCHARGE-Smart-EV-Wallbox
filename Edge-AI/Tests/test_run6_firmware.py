"""Run 6 static checks on the firmware sources (compile-only project: the
device is not run here). Behaviour is tested natively in
firmware/test/test_undervoltage and firmware/test/test_comm_link."""
import re
from pathlib import Path

FW = Path(__file__).resolve().parents[2] / "firmware" / "smartcharge_wallbox"
SRC = FW / "src"


def read(p: Path) -> str:
    return p.read_text(encoding="utf-8")


def test_status_json_has_stack_watermark():
    proto = read(SRC / "net" / "Protocol.cpp")
    ino = read(FW / "smartcharge_wallbox.ino")
    # telemetry() (= serial `status`, /api/status, cloud sync) carries device.stack
    assert 'stackTelemetry(d["stack"].to<JsonObject>())' in proto
    assert "uxTaskGetStackHighWaterMark" in ino
    assert re.search(r'\{"anomaly", 6144, -1\}', ino), "AnomalyTask (6 KB) is sampled"
    assert 'o["stackFreeBytes"]' in ino, "anomaly block also carries its own watermark"
    assert "[stat] stackFree anomaly=" in ino, "[stat] log line"


def test_207v_lower_limit_removed_and_uv_policy_wired():
    cfg = read(SRC / "config.h")
    ctl = read(SRC / "core" / "WallboxController.cpp")
    assert "kVoltageMinV" not in cfg and "kVoltageMinV" not in ctl
    assert "207" not in re.sub(r"//.*", "", cfg), "no 207 V constant left in code"
    assert "kUvStopBelowV = 195.0f" in cfg and "kUvResumeAtV = 200.0f" in cfg
    assert "kUvStopAfterMs = 10000" in cfg and "kUvResumeAfterMs = 30000" in cfg
    for key in ('"uvStopV"', '"uvStopS"', '"uvResV"', '"uvResS"'):
        assert key in ctl, f"NVS key {key}"
    assert "return Reject::Undervoltage" in ctl
    assert "autoResume(now)" in ctl and "autoResumeAllowed(in)" in ctl, "single automatic-resume gate"
    pol = read(SRC / "core" / "UndervoltagePolicy.h")
    assert "kProtectorTripV = 190.0f" in pol and "c.stopBelowV > kProtectorTripV" in pol


def test_remote_commands_gated_offline():
    proto = read(SRC / "net" / "Protocol.cpp")
    api = read(SRC / "net" / "ApiServer.cpp")
    console = read(SRC / "net" / "SerialConsole.cpp")
    assert "wb.remoteGate(cmd, id)" in proto
    assert api.count("remoteGate(") >= 2, "REST control routes + START"
    assert "handleCommand(wb_, in, ack, /*remote=*/false)" in console, "serial console is local"
    # local RFID stop path does not go through the gate
    ctl = read(SRC / "core" / "WallboxController.cpp")
    hs = ctl[ctl.index("void WallboxController::handleScan"):ctl.index("// ───────────────────────── Main tick")]
    assert "remoteGate" not in hs and "Charging stopped by card" in hs
