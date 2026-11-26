# SmartCharge ESP32 firmware

Firmware for the ESP32 wallbox controller.

| Subsystem | Status |
|---|---|
| RFID | **real MFRC522 on SPI** (default, see `docs/RFID_MFRC522.md`), or simulated (`RFID_BACKEND=0`) |
| Measurement (ZMPT101B / SCT-013) | simulated: a physical model sampled through the real metering code |
| Relay / contactor | simulated: no relay GPIO is driven, nothing is connected to mains |

Wi-Fi, protocol v1, WebSocket/HTTP, the state machine and supervision are all real.

- Board: ESP32-D0WD-V3 dev board (CP210x USB), Arduino core `esp32:esp32` 3.3.12
- Version: `1.0.0-sim`, protocol v1 (see `../smartcharge/docs/ESP32_PROTOCOL.md`)
- Test report: `../ESP32_INTEGRATION_TEST_REPORT.md`

## Layout

```
smartcharge_wallbox/
  smartcharge_wallbox.ino      wiring: simulated HAL → metering → controller → API
  src/config.h                 version, limits, timing
  src/types.h                  states / faults / wire names (match the app)
  src/hal/Interfaces.h         VoltageSensor, CurrentSensor, ContactorController, RfidReader, PowerSupplyMonitor
  src/hal/AdcSensors.h         REAL ZMPT101B / SCT-013-100 ADC drivers (pin stats, guarded calibration)
  src/metering/ChannelValidity.h  per-channel validity rules (host-tested: test/test_channel_validity)
  src/hal/Mfrc522RfidReader.*  real MFRC522 driver (SPI, own task, debounce, health/recovery, `rfid diag`)
  src/core/CardDirectory.*     authorized cards (NVS) — authorization policy
  src/sim/SimulatedHardware.*  plant model + simulated sensors / contactor / RFID / backup
  src/metering/                PowerCalculator (RMS, P=mean(v·i), PF, f), EnergyMeter, MeasurementEngine (4 kHz task)
  src/core/WallboxController.* state machine, supervision, sessions, events
  src/net/                     Protocol v1 JSON, ApiServer (WS + HTTP), WifiManager, SerialConsole
libraries/                     vendored ArduinoJson 7.4.3, Async TCP 3.5.0, ESP Async WebServer 3.12.1, MFRC522 1.4.12
tools/                         e2e_test.py, rfid_physical_test.py, rfid_retest.py, provision_wifi.py, serial_*.py benches,
                               fake_esp32.py + repro_reconnect.py (app link tests without hardware), smartcharge-e2e.apk
docs/HARDWARE_INTEGRATION.md   replacing the simulation with real hardware
docs/RFID_MFRC522.md           MFRC522 wiring, configuration, tests, troubleshooting
docs/SUPPLY_AND_COMM_POLICY.md  undervoltage (195 V / 10 s, resume 200 V / 30 s) + comm-loss policy, stack watermark (Run 6)
test_results/                  acceptance-test runs (logs, JSON, screenshots)
```

## Build and flash

Real-MFRC522 build (default):

```bash
arduino-cli compile --fqbn esp32:esp32:esp32 --build-path .build/mfrc522 --libraries libraries --output-dir build smartcharge_wallbox
```

Simulated-RFID build (CI / `tools/e2e_test.py`):

```bash
arduino-cli compile --fqbn esp32:esp32:esp32 --build-path .build/sim --build-property "compiler.cpp.extra_flags=-DRFID_BACKEND=0" --libraries libraries --output-dir build_sim smartcharge_wallbox
```

Flash either build:

```bash
arduino-cli upload --fqbn esp32:esp32:esp32 -p COM7 --input-dir build smartcharge_wallbox
```

(`arduino-cli` ships with Arduino IDE 2 under
`…\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`.)

## Network

- No stored credentials → access point **SmartCharge-WB001** (password
  `smartcharge`, development only) at `192.168.4.1`.
- To join an existing Wi-Fi network, run `python tools/provision_wifi.py`. The
  password is typed there, stored only in the ESP32's NVS, and never written to
  source or logs. NTP time is used when the network has Internet access.
- Local only: no cloud, no port forwarding.

## API (port 80)

| | |
|---|---|
| `ws://<ip>/ws` | protocol v1: `hello`, 2 Hz `telemetry`, `event`, `rfid`, `cmd` → `ack` |
| `GET /api/v1/hello`, `GET /api/v1/telemetry`, `POST /api/v1/cmd` | protocol v1 over HTTP (app fallback transport) |
| `GET /api/health`, `/api/status`, `/api/measurements`, `/api/session`, `/api/sessions`, `/api/events` | diagnostics |
| `POST /api/charging/start` `/stop` `/pause` `/resume`, `/api/auth/request`, `/api/fault/clear` | control (same validation as the app's commands) |
| `POST /api/rfid/simulate {"authorized":true}` | simulated card at the reader |
| `POST /api/grid/simulate {"available":false}` | simulated grid loss / restore |
| `POST /api/fault/simulate {"fault":"VOLTAGE_SENSOR","active":true}` | simulated fault |
| `POST /api/sim/load {"amps":16}`, `POST /api/sim/offline {"seconds":20}` | vehicle demand; communication-loss test |

Rejected commands return HTTP 409 with `{"ok":false,"reason":"NOT_AUTHORIZED"|…}`.

## Serial console (115200 baud)

`help`, `ip`, `status`, `json {…cmd…}`, `card add [label]|list|del <i>|clear`,
`rfid diag` (MFRC522 build), `rfid ok|deny` (simulated build), `grid on|off`,
`fault <CODE> on|off`, `clear`, `load <A>`, `net off <s>`, `wifi scan`,
`wifi "<ssid>" "<password>"`, `wifi clear`, `reboot`.

## Acceptance test

```bash
python tools/e2e_test.py
```

This needs the **simulated-RFID** build, because it injects cards through
`/api/rfid/simulate`. The physical reader is tested with
`python tools/rfid_physical_test.py` on the MFRC522 build. It takes about 2
minutes and needs someone to tap the card.

This drives the Flutter app on an emulator or phone (test APK built with
`--dart-define=WALLBOX_HOST=<ip> --dart-define=E2E_SEMANTICS=true --dart-define=E2E_TRACE=true`),
and checks both the ESP32's state and what the app shows. Requires `pyserial`,
`websocket-client`, `uiautomator2`.
