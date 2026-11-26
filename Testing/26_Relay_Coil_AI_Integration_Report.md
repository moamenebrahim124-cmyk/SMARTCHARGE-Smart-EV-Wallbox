# Relay/contactor-coil control, AI advisory hardening, end-to-end integration — 2026-11-26

Firmware **1.7.0** · backend (not deployed) · app (not rebuilt as APK). Tags: **SW** software-verified (tests) ·
**BUILD** compiled · **PENDING-HW** needs physical measurement. Nothing in this report was tested on the physical box.

## 1. What changed

### Firmware (`firmware/smartcharge_wallbox`)
| File | Change |
|---|---|
| `src/core/CoilInterlock.h` (new) | Pure-C++ coil permit: GPIO12 HIGH only if logic ON **and** no blocking fault, loop heartbeat < 2 s, valid measurement < 2 s, grid present at turn-on, no simulation/test override, max ON time (DEMO 65 s / commissioned 24 h + 2 min). Every block while ON is latched until the controller switches OFF. |
| `src/core/CommandOrigin.h` (new) | `ai-`-prefixed commands (AI proposals) may only STOP / PAUSE / GET_*. |
| `src/hal/RelayController.h` | Still the only writer of GPIO12. Now: `service()` heartbeat from `loop()`, interlock evaluation, independent `esp_timer` guard (100 ms) that can only drive LOW, spinlock between guard and loop, `outputHigh()` / `blockReason()` / `guardTrips()`. |
| `src/hal/RelayContactor.h` | Relay-live builds infer contactor feedback from the **real coil output**, not the simulated plant. |
| `src/config.h` | Build profiles: default (relay held LOW), `DEMO_MODE`, new `MAINS_COMMISSIONED` (requires `HW_CHECKLIST_SIGNED=1`). Every relay-live build: real meter + real MFRC522 enforced at compile time. `FW_VERSION` 1.7.0. |
| `smartcharge_wallbox.ino` | `relay.service(...)` every loop (replaces the DEMO-only 65 s check); simulation hooks null in **all** relay-live builds; `meter test` injection compiled out of relay-live builds (it could scale a noise voltage above the 150 V grid threshold); `[stat] coil out=… block=… guardTrips=…`. |
| `src/core/WallboxController.*` | Strict DEMO checks (invalid window while energized → trip; single-window over-voltage) now apply to every relay-live build; accessors for the interlock. |
| `src/net/Protocol.cpp` | Telemetry `device.hw.relayOutput`, `relayBlock`; `hw.contactor = INFERRED` in relay-live builds; AI-origin gate in the command dispatcher. |
| `src/net/SerialConsole.cpp` | `house sim` refused in every relay-live build. |

### Changes after the owner's clarifications (2026-11-26)
| Note | Result |
|---|---|
| 1. GPIO source of truth (TFT D0 = 21, relay = 12 via BC547, HIGH = ON, 10 kΩ pull-down) | **No pin changed.** `test_gpio_map` (9) still passes; `test_build_profiles` checks that only `RelayController.h` writes GPIO12. |
| 2. Voltage sensor | First stated as missing, then **corrected by the owner: the ZMPT101B is installed and calibrated**. Default is `VOLTAGE_SENSOR_INSTALLED=1` for the default, DEMO and commissioned builds: voltage, grid presence, power, energy, over/under-voltage and grid-loss detection are active as before. The `=0` option (bench boards without a ZMPT) is kept: voltage channel `NOT_INSTALLED`, values `null`, app shows "not measured" and never bills 0 kWh. |
| 3. Wi-Fi/backend loss must not stop a local RFID session | Already the Run 6/7 policy and unchanged: session continues, remote START/RESUME/config rejected `OFFLINE`, STOP always accepted. The coil interlock uses only internal signals (loop heartbeat, measurement), never the network. Covered by `test_comm_link` (36 checks). |
| 4. House-load management with hysteresis | Already implemented and host-tested (`core/LoadManager.h`, `test_load_manager` 20): pause above the configurable limit (20–100 A) for 5 windows, resume below `limit − 20 A` for 60 s, ≥ 120 s between automatic switches; now also respects the 30 s min ON. **It cannot act on your hardware:** with no house CT there is no house reading, so it reports DISABLED (never invents one). Fit a 2nd SCT-013 on the main (GPIO36) and build `-DHOUSE_CT_INSTALLED=1`. |
| 5. Minimum contactor ON/OFF 30–60 s | New `core/SwitchTiming.h`: **min OFF 30 s** (START/RESUME rejected `MIN_SWITCH_INTERVAL` without consuming the card grant; also 30 s after reset; RelayLogic's own min OFF raised from 2 s to 30 s), **min ON 30 s** for load-management pauses. STOP, faults, grid loss, undervoltage and the interlock are never delayed. `static_assert` keeps both within 30–60 s. |
| 6. Hardware test procedure | `firmware/docs/HARDWARE_TEST_PROCEDURE.md`: sections A–F, each step with Expected and blank Actual / Pass-Fail columns. |

### Session length limit (commissioned build)
The first draft used a 14 h coil backstop, which **could cut a full charge** (14 h × 3.68 kW = 51 kWh at 16 A). Now:
the controller stops cleanly (`AUTO_STOPPED`) after **24 h** of continuous charging and the coil interlock's
independent backstop is at **24 h + 2 min**; both restart after a pause. 24 h covers ≈ 88 kWh at 16 A, 55 kWh at
10 A, 33 kWh at the 6 A minimum. DEMO build unchanged (clean stop 60 s, hard 65 s); default build never energizes.

### Backend (`cloud`)
| File | Change |
|---|---|
| `lib/mission_control.js` | AI/mission proposals may only be STOP/PAUSE. `RESUME` refused (`RESUME_REQUIRES_USER`) — before, an approved AI RESUME could be queued in `live` mode and re-energize the coil. |
| `lib/agent/evidence.js` (new) | Deterministic `evidence` per reply (REAL / UNVERIFIED / SIMULATED / USER_ENTERED / ESTIMATE / UNKNOWN) from the tools that ran; battery-% claim guard (EN + AR) appends a correction and audits it. |
| `lib/agent/agent.js`, `tools.js` | Prompt/tool text: de-energize-only; reply carries `evidence`, `claimGuard`, `advisoryOnly`. |
| `lib/telemetry.js` | Passes `relayOutput` / `relayBlock` / `voltageSensor` / `gridMeasured` through. |

### App (`smartcharge`)
| File | Change |
|---|---|
| `models/wallbox_status.dart`, `services/esp32/esp32_codec.dart` | `relayMode`, `relayOutputOn`, `relayBlock` decoded (null for older firmware). |
| `screens/dashboard/hero_section.dart` | Wallbox sheet shows "Coil relay (GPIO12)" and "Coil output" rows; grid "Not measured" without a voltage sensor. |
| `models/*`, codec, start sheet, session screens, `cost_tracker.dart` | `SensorStatus.notInstalled`, `ChannelState.notInstalled`, `gridMeasured`, `ChargingSession.energyMeasured`; START checklist accepts "voltage sensor not installed / grid not measured"; unmeasured sessions show "—" and are excluded from cost; `MIN_SWITCH_INTERVAL` message. |
| `state/mission_control.dart`, `screens/mission_control/mission_widgets.dart` | AI replies show "Data used:" chips with provenance (measured / measured, uncalibrated / SIMULATED / your input / unavailable). |

UI otherwise unchanged. The app Simulator / Twin were already isolated (origin-stamped commands, physical command gate) and were not modified.

## 2. Verification

### 2a. Verified on the real ESP32 (2026-11-26, COM7, mains disconnected, relay-OFF build only)
Evidence: `firmware/test_results/flash_1.7.0_20261126/` (`SECTION_A_RESULTS.md`).
- Flash of `build_20261126/fc` (relay hardware-disabled): all regions "Hash of data verified"; NVS not written.
- Boot: `[relay] init GPIO12 driven LOW` first; `fw 1.7.0`; banner HW DISABLED; ZMPT factor 840.2 REFERENCE kept.
- Stored settings identical (backup CRC `d47592cc` before/after; decoded NVS 93/93 entries equal).
- GPIO35 (ZMPT101B): `NO_AC`, 0 V, pin mean ≈ 1766 mV, 10.8–12.1 mV RMS with mains disconnected.
- Mains-loss detection while idle: `GRID_LOST` → `GRID_OFF`, `NO_GRID` screen, START/authorization refused `GRID_UNAVAILABLE`.
- AI-origin gate on the device: `ai-` RESUME → `NOT_AUTHORIZED`.
- New telemetry fields present: `voltageSensor`, `relayOutput OFF`, `relayBlock HW_DISABLED`, `gridMeasured true`.
- 5/5 EN resets boot cleanly; cloud link back ONLINE.
- Owner observations: relay LED off and no click during boots, 5 EN resets and 2 USB replugs; real card tap → "grid unavailable"
  on the TFT and `card ignored: grid unavailable` on serial; CT unplug → `CURRENT_SENSOR` fault with current `null`, replug clears it.
  GPIO12 multimeter reading: skipped by owner (firmware read-back `gpio12=0` only).
- **Findings:** (1) after the CT replug the current channel read 6–8 A of noise with mains disconnected → a **false, latched
  `CONTACTOR_WELDED`** (blocks START); (2) an unexplained ≈ 4 s voltage-channel midpoint excursion (`VOLTAGE_SENSOR` fault,
  self-cleared) with nobody touching the ZMPT. Both point to sensor wiring/ground/connector problems (F9) that must be fixed
  before any mains or coil test.
- **Not run:** anything with mains connected (A4c–A6, B–F), any energized coil.

### 2b. Software only (this PC)
| What | Result |
|---|---|
| Firmware host tests (12 suites) `cd firmware/test && bash run_all.sh` | **656/656** checks (also in the repo layout) |
| ESP32 compile default / relay-OFF (`fc`) | EXIT 0, 1,385,731 B (70 %), sha256 `a639c97e…49db` — **flashed** |
| ESP32 compile DEMO | EXIT 0, 1,386,615 B, sha256 `9f7ebc48…110f` — not flashed |
| ESP32 compile commissioned (`HW_CHECKLIST_SIGNED=1`, compile check) | EXIT 0, 1,386,531 B — folder `commissioned_COMPILE_CHECK_ONLY_DO_NOT_FLASH` |
| ESP32 compile simulated (CI) | EXIT 0, 1,361,731 B |
| Backend `npm test` | **112/112** |
| Flutter `flutter test` / `flutter analyze` | **368 passed, 2 skipped** / no issues |
| Edge AI `python -m pytest -q tests` | **70 passed, 1 skipped** |
| Coil interlock, min ON/OFF, 24 h limit, energized grid-loss → session end | host tests + code review only |

## 3. Still blocked / not verified
- **Physical relay + contactor coil:** never energized with these changes. Every item H1–H17 of
  `firmware/docs/RELAY_CONTACTOR_COMMISSIONING.md` is open (contactor coil rating, relay contact rating vs coil inrush,
  snubber, conductor ≥ 25 A, coil pull-in/drop-out, outlet dead when coil OFF, interlock drop on a pulled sensor).
- **Mains-loss detection** (ZMPT fitted): seen on hardware only while idle (17 Nov: `GRID_LOST` → `GRID_OFF`, relay OFF). With the coil energized it is code-reviewed and compiled, not observed — procedure B7 / C5.
- **Load management** has no house sensor to act on.
- **Current calibration with a known load** (`cal i1 ref <A>`): still pending — until then measurements are `UNVERIFIED`.
- **Nothing flashed, nothing deployed, no APK built.** The device still runs 1.6.1 rev. 2; the live backend is Neon deployment #3.
- **Live AI:** the mock-model tests prove the guards; a real Gemini call was not made in this run (`npm run test:gemini-live` needs `GEMINI_API_KEY` in your shell).
- The SoC guard is a heuristic for numbers next to battery words; it is a safety net behind the prompt, not a proof.

## 4. Next steps for you
1. Read and keep the default build on the box (`RELAY_HW_DISABLED=1`) until the checklist is done.
2. Flash the 1.7.0 default build `firmware/build_20261126/fc` (relay stays LOW; note: START is now refused for 30 s after boot/STOP) and run section A of `firmware/docs/HARDWARE_TEST_PROCEDURE.md`.
3. With mains isolation rules: record H1–H6, fit/confirm the snubber (H10), then H7–H9 on the bench.
4. DEMO build, **no load** on the outlet: H11–H13. Then H15 calibration and H16 idle check.
5. Only then: commissioned build with `-DHW_CHECKLIST_SIGNED=1`, supervised H17.
6. Deploy the backend bundle (`cloud/scripts/deploy-function.ps1`) so the AI RESUME block and evidence go live; rebuild the APK.
