# ESP32 Integration Test Report — SmartCharge Wallbox

**Result: 12 / 12 PASS** (11 required acceptance tests + 1 extra), final run `run_20260930_051753`, 30 Sep 2026.

> ⚠️ **Real sensors are not connected yet.** In this test:
> - **electrical measurements are simulated** (a physical model sampled through the real metering code),
> - **RFID is simulated** (test hook in place of a card at the reader),
> - **the contactor is simulated** (no relay output is driven — no GPIO is configured at all),
> - **no mains switching was performed** and nothing was connected to mains.
>
> What *is* real: the ESP32 hardware, its Wi-Fi, the firmware (state machine, supervision, DSP chain, protocol, WebSocket/HTTP server) and the Flutter app talking to it over the network.

## 1. System under test

| Item | Value |
|---|---|
| ESP32 board | ESP32-D0WD-V3 rev 3.1, dual core 240 MHz, 40 MHz crystal, CP210x USB-UART (COM7), MAC 20:e7:c8:ba:4e:8c |
| Firmware | `1.0.0-sim` (build 30 Sep 2026), Arduino core esp32 3.3.12, ArduinoJson 7.4.3, Async TCP 3.5.0, ESP Async WebServer 3.12.1 |
| Flash use | 1 082 641 B of 1 310 720 B (82 %); free heap during test ≈ 145 kB |
| Protocol | SmartCharge v1 (`smartcharge/docs/ESP32_PROTOCOL.md`) |
| App | SmartCharge 1.0.0 (Flutter 3.47.5), debug test build: `--dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=E2E_SEMANTICS=true --dart-define=E2E_TRACE=true` |
| App device | Android emulator "SmartCharge Pixel" (Pixel 7 profile, Android 37) |
| Transport | WebSocket `ws://192.168.4.1/ws` (app default); HTTP fallback also implemented |
| Test runner | `firmware/tools/e2e_test.py` — drives the app via adb + uiautomator2, checks ESP32 state via REST/WebSocket/serial, takes screenshots |

## 2. Wi-Fi connection

| | |
|---|---|
| Mode | ESP32 **access point** `SmartCharge-WB001` (WPA2, dev password) — chosen for this test so no home/hotspot credentials were needed |
| ESP32 IP | **192.168.4.1** (printed on serial at boot: `[wifi] ACCESS POINT ssid=SmartCharge-WB001 ip=192.168.4.1`) |
| Reachability | PC joined the AP; `GET /api/health` → HTTP 200 within 18 s of joining |
| Station mode | Implemented (credentials stored in ESP32 NVS via `tools/provision_wifi.py`, never in source); not exercised in this run |
| Exposure | Local network only — no Internet exposure, no port forwarding, no cloud |

## 3. API endpoints (verified)

| Endpoint | Used by | Verified in |
|---|---|---|
| `ws://192.168.4.1/ws` — `hello`, telemetry 2 Hz, `event`, `rfid`, `cmd`→`ack` | **the app** | T1–T12 (telemetry measured at 2.2 Hz) |
| `GET /api/health` | runner | T1, T10, T11 |
| `GET /api/status` (full telemetry frame) | runner | every test |
| `GET /api/sessions`, `/api/events` | runner | T8, archive |
| `POST /api/charging/start` | runner | T7 (→409 NOT_AUTHORIZED), T8 (→409 GRID_UNAVAILABLE), T12 (→409 SENSOR_FAULT) |
| `POST /api/auth/request` | runner | T8 |
| `POST /api/rfid/simulate` | runner | T6 (authorized), T7 (denied), T8 |
| `POST /api/grid/simulate` | runner | T8 (off), T9 (on) |
| `POST /api/fault/simulate`, `/api/fault/clear` | runner | T12 |
| Serial `net off 35` (API unreachable, Wi-Fi up) | runner | T10/T11 |
| `GET /api/v1/hello`, `/api/v1/telemetry`, `POST /api/v1/cmd`, `/api/measurements`, `/api/session`, `/api/sim/*` | — | implemented; HTTP transport not exercised in this run |

## 4. Flutter connection

The app (ESP32 mode, host 192.168.4.1, WebSocket) connected on first launch in **3.1 s** and showed
*Garage Wallbox · READY · Connected · Wi-Fi · WebSocket · WB-001*. All app commands in the tests
(`REQUEST_AUTHORIZATION`, `START_CHARGING`, `STOP_CHARGING`, `GET_SESSIONS`) travelled app → Wi-Fi → ESP32 and were
acknowledged; 163 telemetry frames were traced in the app log during the run.

## 5. Test results

Evidence folder: `firmware/test_results/run_20260930_051753/` (screenshots, `results.json`, `runner.log`,
`esp32_serial.log`, `app_logcat.log`, `esp32_sessions.json`, `esp32_events.json`).

| # | Test | Expected | Actual | Result |
|---|---|---|---|---|
| T1 | ESP32 boots / Wi-Fi / app connects | Wi-Fi up, IP shown, app connects | Health 200, fw 1.0.0-sim, source SIMULATED, serial `IP 192.168.4.1 mode=AP`; app welcome "Connected" in 3.1 s | **PASS** |
| T2 | Status request | Correct status returned and shown | `/api/status`: IDLE, contactor OPEN, grid true, backup false, 230.5 V, 50.00 Hz. WebSocket: first frame `hello`, telemetry 2.2 Hz, `GET_STATUS` ack ok. App shows WB-001 + Live | **PASS** |
| T3 | Start charging | charging = true, contactor = true, app updates immediately | Tap *START CHARGING* in app → ESP32 CHARGING/CLOSED immediately (first poll); app shows CHARGING after 2.0 s | **PASS** |
| T4 | Measurements | Continuous update, P ≈ V·I·PF, energy integrates power | 14 samples / 13.3 s; current soft-starts 11.7 → 14.7 → 15.6 → 16.0 A; V 228–231 V; f 49.99–50.01 Hz; PF 0.988–0.990; **max \|P − V·I·PF\| = 0.07 %**; energy 1.5 → 14.3 Wh vs ∫P dt 12.6 Wh (**1.7 %**), monotonic | **PASS** |
| T5 | Stop charging | charging = false, contactor = false, I → 0, P → 0 | App *STOP* → confirmation dialog → hold-to-confirm → ESP32 COMPLETED, contactor OPEN, I = 0 A, P = 0 W; app shows COMPLETED | **PASS** |
| T6 | RFID authorized | App shows authenticated state | App *Start* → ESP32 AUTH_REQUIRED (app shows READY FOR AUTHENTICATION); authorized card → app **CARD VERIFIED · Welcome, Owner** after 1.8 s → READY TO CHARGE with wallbox-reported system check; ESP32 READY / rfid AUTHENTICATED | **PASS** |
| T7 | RFID denied | Charging cannot start | Unknown card → app **ACCESS DENIED**; ESP32 rfid DENIED; REST start → 409 NOT_AUTHORIZED; protocol START → NOT_AUTHORIZED; contactor stays OPEN | **PASS** |
| T8 | Grid failure | Charging stops, contactor OFF, backup ON; app shows GRID POWER LOST / CHARGING STOPPED / ELECTRONICS BACKUP ACTIVE | Charging at 10.3 A → grid cut → ESP32 GRID_OFF in 1.1 s: contactor OPEN, backup true, 0 V / 0 A; session closed as **GRID_LOSS**; start → GRID_UNAVAILABLE. App banner *GRID POWER LOST · Charging stopped · Electronics backup active* immediately; no "EV on battery" wording (verified by text scan) | **PASS** |
| T9 | Grid restoration | Grid returns, backup OFF, charging stays OFF | ESP32 IDLE / grid true / backup false in 1.3 s; app *GRID POWER RESTORED · Wallbox ready*; **10 s later still IDLE, contactor OPEN, 0 A** (no auto-restart) | **PASS** |
| T10 | ESP32 disconnect | App detects loss, shows WALLBOX OFFLINE, no crash | ESP32 API taken offline (HTTP 503, WebSocket closed) → app **WALLBOX OFFLINE · Retrying…** immediately; app process alive | **PASS** |
| T11 | ESP32 reconnect | App reconnects automatically, live data returns | API back → app reconnected and shows *Live · READY* after 14.4 s (backoff); ESP32 reports 1 WebSocket client | **PASS** |
| T12 | Sensor fault (extra) | Fault blocks charging, value shown unavailable, clears cleanly | VOLTAGE_SENSOR fault → ESP32 FAULT, `voltageV: null`; app *VOLTAGE SENSING UNAVAILABLE*, power "—"; start → SENSOR_FAULT; cleared → IDLE | **PASS** |

### Screenshots (final run)

| | | | |
|---|---|---|---|
| ![T1](firmware/test_results/run_20260930_051753/T01_welcome_connected.png) T1 connected | ![T3](firmware/test_results/run_20260930_051753/T03_charging_started.png) T3 charging | ![T4](firmware/test_results/run_20260930_051753/T04_live_measurements.png) T4 live values | ![T5](firmware/test_results/run_20260930_051753/T05a_stop_dialog.png) T5 stop dialog |
| ![T6](firmware/test_results/run_20260930_051753/T06b_card_verified.png) T6 card verified | ![T7](firmware/test_results/run_20260930_051753/T07_access_denied.png) T7 access denied | ![T8](firmware/test_results/run_20260930_051753/T08_grid_failure.png) T8 grid lost | ![T9](firmware/test_results/run_20260930_051753/T09a_grid_restored.png) T9 grid restored |
| ![T10](firmware/test_results/run_20260930_051753/T10_wallbox_offline.png) T10 offline | ![T11](firmware/test_results/run_20260930_051753/T11_reconnected_live.png) T11 reconnected | ![T12](firmware/test_results/run_20260930_051753/T12a_sensor_fault.png) T12 sensor fault | ![T2](firmware/test_results/run_20260930_051753/T02_dashboard_status.png) T2 status |

## 6. Defects found and fixed during integration

The first two runs failed tests (evidence kept in `firmware/test_results/run1_20260930_043623_5of12/` and `run2_20260930_050537_partial/`); each failure was diagnosed from ESP32 serial logs, app screenshots and frame traces, then fixed and covered by a test.

| # | Where | Symptom | Root cause | Fix |
|---|---|---|---|---|
| 1 | Firmware (simulation) | Power/PF erratic (P = 0 with PF 0.995) in serial bench test | Voltage and current sensors each took their own waveform snapshot → random phase | Both channels share one sampling window (as real simultaneous sampling does). P now matches V·I·PF within 0.07 % |
| 2 | Firmware (controller) | Run 1 T8: grid-loss session recorded as `FAULT` | Contactor feedback drops instantly on grid loss (coil unpowered) while grid loss is debounced over 2 windows → false `CONTACTOR` fault | Feedback mismatch counts only when the latest window shows grid present. Verified on bench (`GRID_LOSS`) and in run 3 |
| 3 | App (ESP32 service) | Run 1 T10/T11: app stuck on "Connecting" forever after the link dropped | Transport `close()` awaited `StreamController.close()` with no listener — never completes → reconnect loop hung | Don't await listener-less close; service caps `close()` at 2 s. Retries after a drop now show *WALLBOX OFFLINE* with countdown. Regression tests `esp32_reconnect_test.dart` |
| 4 | App (start sheet) | Run 2 T7: sheet stuck on "VERIFYING CARD" after a denied card | ESP32 delivers `rfid DENIED` and `event` as separate frames before the next telemetry; the event re-notified an *older* AUTHENTICATING state, which moved the sheet back to verifying | Sheet reacts to state *transitions* only and also follows telemetry `rfid` state. Regression test `start_sheet_rfid_race_test.dart` (fails on old code, passes now) |
| 5 | App (codec) | Session durations would be 0 without NTP | ESP32 in AP mode has no wall clock | Firmware sends relative ages (`startAgoS`, `agoS`, …); codec uses them as fallback. Unit test added |
| 6 | Firmware | `/api/health` reported `ip 0.0.0.0` in AP mode | Used station IP | Reports AP IP + `wifiMode` (fixed after run 3; compile-verified, cosmetic) |

App unit/widget tests: **24/24 pass**; `flutter analyze`: no issues.

## 7. Known limitations

- All electrical values, RFID cards, grid presence, backup status and contactor are **simulated** (see top). No real sensor accuracy, ADC noise, calibration or contactor behaviour has been tested.
- Tested in ESP32 **access-point** mode; station mode (joining a home network) is implemented but was not part of this run. No NTP in AP mode → app uses relative times (handled).
- Tested with the WebSocket transport; the HTTP-polling fallback is implemented on both sides but not exercised.
- App tested on the Android emulator only, not on a physical phone.
- Session history is kept in ESP32 RAM (last 12 sessions) and is lost on reboot; configuration and the session counter persist in NVS.
- The overcurrent cutoff is a **software** supervision function, not a certified protective device; the bticino FA811C25 C25 MCB remains the protection.
- The dev AP password is fixed in firmware (`smartcharge`); change it or disable the AP fallback for anything beyond bench testing.
- The emulator reported the host has less RAM than recommended (16 GB); this slowed emulator boots but did not affect results.

## 8. Next hardware steps

Detailed procedure: `firmware/docs/HARDWARE_INTEGRATION.md`. In short:

1. **Confirm modules and board layout**, then assign pins in `src/hal/RealHardware.h` (all `-1` today, guarded by `static_assert`). Use ADC1 pins for both sensors.
2. **ZMPT101B → signal conditioning → ESP32 ADC → voltage processing**: bias to mid-rail, scale into ~0.15–3.1 V, RC anti-alias; calibrate `kVoltsPerAdcVolt` against a reference meter.
3. **SCT-013 → burden/conditioning → ESP32 ADC → current processing**: select variant (SCT-013-000 needs an external burden resistor; -015…-100 have one built in), bias to mid-rail, calibrate `kAmpsPerAdcVolt` and phase.
4. **RFID → ESP32**: implement `RfidReader` for the chosen module (MFRC522/PN532); move the card directory to NVS.
5. **Relay → contactor control**: relay drives only the coil circuit; add a contactor auxiliary contact for feedback; boot state OPEN.
6. Backup power-path "on battery" signal → `PowerSupplyMonitor`.
7. Set `HW_SIMULATED 0`, instantiate the real classes, bench-test **without mains** (signal generator / low-voltage test transformer), then have mains wiring done and checked by a qualified electrician.
8. Re-run `firmware/tools/e2e_test.py`; the protocol and the app remain unchanged.

---

## 9. Update 30 Sep 2026 — RFID stage: real MFRC522 reader

**Hardware now real:** ESP32 + MFRC522 (RC522-compatible clone, VersionReg `0x18`) on SPI.
SDA/SS→GPIO5, SCK→18, MOSI→23, MISO→19, RST→22, 3.3 V, IRQ not connected.

**Still simulated:** measurements, contactor/relay and grid. No relay GPIO was driven, and nothing was connected to mains.

| Test | Type | Result |
|---|---|---|
| Firmware build, MFRC522 variant | automated | PASS: 1 103 861 B (84 %); only warning is the MFRC522 library's own `DEPRECATED` macro |
| Firmware build, simulated-RFID variant | automated | PASS: 1 088 717 B |
| Flutter unit/widget tests | automated | **26/26 PASS** (+2 new: reconnect UI notification, codec with `hw` fields) |
| Serial bench: state machine / grid loss | real ESP32, simulated RFID | PASS |
| Serial bench: card directory + enrollment | real ESP32, simulated RFID | **10/10 PASS** |
| RFID fail-safe (reader not answering) | real ESP32, MFRC522 build | PASS: RFID_READER fault, START → NOT_AUTHORIZED, contactor OPEN |
| E2E regression suite (app ↔ Wi-Fi ↔ ESP32) | real ESP32, simulated RFID | **12/12 PASS** (`firmware/test_results/run_20260930_124431_regression_12of12`) |
| Physical MFRC522 + real cards | **REAL HARDWARE** | see `firmware/docs/RFID_MFRC522.md` §9: run 1 7/7; final firmware 5/7 + retest (all required behaviours seen) |

Defects found and fixed in this stage:
1. Reader validation accepted noise: a VersionReg whitelist was replaced by a register read-back plus an antenna check.
2. A new measurement-window guard dropped ~50 % of windows under Wi-Fi load. It caused a real regression (grid loss undetected for 6 s) and was replaced by time-weighted DSP plus a 10 ms gap limit (1 drop in 1 093 windows).
3. Added a trip on **stale measurements while energized** (2 s → `INVALID_MEASUREMENT`).
4. App: after a reconnect, the UI could stay on "Connecting" while live data flowed (no notification when the state signature was unchanged). Fixed and covered by a regression test.
5. A reader module self-reset was observed, caused by the hardware wiring/supply. It is now recovered immediately and logged.

