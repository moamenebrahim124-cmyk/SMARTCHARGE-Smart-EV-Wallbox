# Final Readiness Report — **SOFTWARE FROZEN v1.5.0** (Run 7, 2026-10-28)

**Status:** software frozen at **v1.5.0** (app 1.5.0+6, firmware Run 7 build, backend Run 7 bundle). Snapshot `D:\app\_release_v1.5.0_20261028\` + `MANIFEST.txt`.
Remaining items are listed only under **🔧 Needs hardware validation** and **⛔ Blocked** below. Run 7 details: `Run7_Report.md`.
No flashing, no hardware command, no app-store publication, no database change was performed in Run 7. **The backend was not deployed** (pre-deploy check 2 failed — see ⛔).

## 🧊 Software — FROZEN v1.5.0
| Item | Evidence |
|---|---|
| STOP always accepted (also OFFLINE), START/resume/config rejected offline | firmware `CommLink.h` `isSafeStopCommand`/`remoteCommandAllowed`, `test_comm_link` 36/36; Simulator + Dart test; backend queues STOP for an offline device (`run7.test.js`); policy doc, protocol doc, manual, handoff |
| July 2026 bill = 462.0 EGP (pre-August table + ≈ 35.6 fixed) | Dart `run7_test.dart`, Python `test_run7.py`, backend `run7.test.js` |
| Current tariff from 2026-08-01 (≈), versioned by billed month | `tariff_versions.dart`, `egypt_tariff.py`, `tariff.js` |
| Household model calibrated to the July bill + Cairo weather; ≈ months stored separately and used by the monthly forecast | `bill_calibration.py`, `egypt_monthly_kwh_approx.json`, `approx_monthly_kwh.dart`, `AppSettings.householdKwhFor` |
| One label "تقريباً" / "≈ Approx." for every non-measured number (SIMULATED/UNCALIBRATED unchanged) | `l10n.dart`, `DataBadge`, model labels, QA report |
| 650 kWh cliff warning with ≈ EGP impact | `Cliff650` + `Cliff650Card` (Cost tab), tests |
| Version 1.5.0 | `pubspec.yaml` 1.5.0+6, `Brand.appVersion` 1.5.0, CHANGELOG |
| All suites green (Run 7) | Python 71/71 (slow incl.) · native comm 36, UV 32, anomaly 51, LM 20, relay 69, power 7, CT 10 · backend 90/90 · Flutter 267 + capture test · analyze clean · firmware compile EXIT 0 (1,373,203 B, 69 %) |
| Release builds | `Final/SmartCharge-1.5.0.apk` sha256 `2571f00c7798313678ee227d2a8ab5938c33c613b63e93540614cda652a3f882`; web 1.5.0+6; both with `CLOUD_URL` = live URL |
| Backend bundle | `.deploy/fn_run7/index.mjs` sha256 `eff7151064015f2256f31465d80ffdf9d5eb9f5a0163a89d7dd01d348784bbfe`, local smoke 8/8; live schema already matches (no migration) |
| Everything from Runs 1–6 | sections below (unchanged evidence) |

## ⛔ Blocked (owner action)
| Item | What to do |
|---|---|
| Backend deploy of the Run 7 bundle | `neonctl` is not logged in on this PC (pre-deploy check 2). Run `npx neonctl@8.11.3 auth`, then the deploy + post-checks + rollback commands in `Final/Deploy_Forecast_Endpoint.md`. Live stays on deployment #1 (2026-10-13) until then; the app works with it. Optional: `GEMINI_API_KEY` for the live assistant (fallback otherwise). |

---
*(History below: Run 5 report with the Run 6 checklist update. Items that were "Needs the user" are now resolved or moved: bills → one July 2026 bill used (Run 7); tariff table → decided (Run 7); deployment approval → given (blocked by CLI login); ACN-Data token → not required for the frozen software (synthetic EV shapes stated as a limitation); flashing / phone check / DEMO contactor test → hardware validation.)*

# Run 5 report (checklist updated in Run 6)

Date: 2026-10-27 · **No flashing, no hardware command, no deployment, no database change was performed.**
Backup before the first Run 5 edit: `D:\app\_backup_pre_run5_final_20261027\` (361 files: firmware sketch/src/test/docs/tools, app lib/test/pubspec/assets/docs, backend lib/test/index/package/schema/README, edge_ai training/tests/models/config/docs, docs, handoff, Edge AI folder).
Run 4 report: `Run4_Report.md`. Hand-in package: `Edge AI\Final\`.

## 0. Prerequisites
Run 1–4 reports read; deliverables present on disk; suites green before Run 5 (Run 4: Flutter 244/244, Python 62+1 skipped, native, backend 83/83, firmware build EXIT 0).

## Readiness checklist

### ✅ Done & verified in software (evidence)
| Item | Evidence |
|---|---|
| Partition `min_spiffs` explicit and reproducible | `firmware/smartcharge_wallbox/sketch.yaml` (`default_fqbn …PartitionScheme=min_spiffs`); compile without `--fqbn` → EXIT 0, 1,361,083 B (69 %) (`edge_ai/reports/fw_build_run5.log`); default partition → `#error` by design (`fw_build_run5_default_partition.log`); boot prints `PARTITIONS: app0 1920 KB (min_spiffs OK), nvs @0x9000` (code, not run on device) |
| Filesystem usage measured | No filesystem at all (no SPIFFS/LittleFS calls, no web assets): 0 B of 128 KB. Persistent data only in NVS, same offset/size in both tables (`default.csv` vs `min_spiffs.csv`: `nvs 0x9000 0x5000`) |
| Card Directory + config export/import | Serial `backup export` → importable lines `backup cfg|cal|card`, CRC-32 end marker; `tools/backup_restore.py export|verify|restore`; CRC algorithm cross-checked against Python `zlib` (match); secrets (Wi-Fi password, cloud secret) excluded by design. Procedure: Hardware_BringUp.md §1–2 |
| NVS across the partition change | Documented: same NVS offset/size, `arduino-cli upload` does not erase all flash → cards/Wi-Fi/calibration/cloud expected to survive; backup as safety net |
| EV sensor SCT-013-100 "100A/1V" | One config value `ct` (NVS, default `SCT-013-100`) → nominal 100 A/V applied to the uncalibrated channel; SCT-013-000 (50 mA, external burden) rejected in firmware and removed from the app list; host test `test_ct_config` 10/10 (scale, signal 0.16–0.20 V RMS = 0.45–0.57 V p-p, thresholds above noise floor, no house CT) |
| Places changed for the sensor | `config.h` (model table, docs), `WallboxController.cpp` (default `SCT-013-100` instead of `SCT-013-030`, validation), `hal/AdcSensors.h` (`setNominal`), `hal/Interfaces.h`, `sim/SimulatedHardware.h` (default model), `hal/RealHardware.h` (skeleton comments), `docs/HARDWARE_INTEGRATION.md` §2 (rewritten: internal burden, bias 1.65 V, noise floor, sampling, offset removal, low-current limit), `edge_ai/CALIBRATION_AND_RETRAINING.md` (050 vs 100 question resolved), app `CtModel` (no -000, default fitted), Settings CT picker text, new **Sensor & calibration** screen (model, scale, burden, bias, signal level, noise floor, thresholds, UNCALIBRATED badge). Historical documents left unchanged: Run 1–3 reports, `ESP32_INTEGRATION_TEST_REPORT.md` (mentions the generic -000 burden case) |
| ADC handling | Existing firmware already uses `analogReadMilliVolts` (eFuse calibration), 800 samples / 200 ms, per-window midpoint removal, median filters; thresholds 0.3 A (persistence) / 0.5 A (no-load) / 1.0 A (current-while-off) are above the estimated 0.2–0.3 A noise floor (estimate, not measured) |
| No house-sensor assumption left (Run 4 verified) | firmware `HOUSE_CT_INSTALLED=0` (GPIO36 not read, LM DISABLED in REAL), anomaly v2 EV-only (`house_rules=False`), app LM row/disabled text, Twin/Simulator house load = SIM-only, docs (Run4_Report §3); `grep` for `GPIO36`/house CT shows only the disabled/optional option and SIM paths |
| ACN-Data | `ACN_API_TOKEN` **not set** → pipeline left on synthetic EV sessions (stated) |
| Forecast endpoint deployment prepared | `Final/Deploy_Forecast_Endpoint.md`: bundle `.deploy/fn_run5/index.mjs` (sha256 0d1fb640…), local smoke load (health 200, auth 401), config (no new env), migration check, exact deploy + rollback commands |
| Visual QA | `test/qa/screens_capture_test.dart` → 120 PNG before + 120 after (`Edge AI/screenshots/`), `qa_report.json`. Fixed: Arabic nav labels and button/app-bar text rendered as boxes (styles without font family), simulation banner missing on 6 sub-pages, 30 more Arabic strings. 0 layout overflow errors before and after |
| Demo scenario | `lib/demo/demo_scenario.dart` + `screens/demo/demo_screen.dart`: 8 steps, captions computed from Simulator/Twin/detector, seed 7, 60×, 220 s (3.7 min), restart button, approval button required, demo owns the virtual clock (deterministic). Tests: runs to completion with approval; two runs give identical captions; import isolation |
| Full verification | §D below — all suites pass, builds succeed |
| Isolation (SIM / AI / anomaly ↛ GPIO/relay/contactor) | Flutter `sim_isolation_test`, `assistant_isolation_test`, `edge_ai_test` (import graph + 0 physical frames for every preset incl. Egyptian + gate rejects SIM origin), new demo isolation test; backend `sim_origin.test.js` (403); firmware static test of anomaly module (no GPIO/relay), SIM data never requests pause (C test) |
| Hardware bring-up kit | `Edge AI/Hardware_BringUp.md` (Arabic + English terms, 8 steps, expected + blank actual fields, safety warnings) |
| Hand-in package | `Edge AI/Final/`: README (AR+EN), Architecture (Mermaid), Results, Limitations_and_FutureWork, User_Manual_AR, CHANGELOG, Deploy_Forecast_Endpoint, APK |
| App version | 1.4.0+5 (`pubspec.yaml`, `Brand.appVersion`) |

### 👤 Needs the user (Run 5/6 — superseded by Run 7, see top)
| Item | What to do |
|---|---|
| Electricity bills / meter readings | Enter in the app (Settings → Egyptian household → Household profile) or `edge_ai/config/egypt_household_profile.json`; then Bill check + `python training/egypt_load.py` (calibration) |
| Tariff table decision | Three conflicting 2026 tables (Run4_Report §2): confirm with your bill or the official EgyptERA page |
| ACN-Data token | Register at ev.caltech.edu, set `ACN_API_TOKEN`, rerun `python training/run_all.py` |
| Deployment approval | Backend (origin check, assistant, forecast): command in `Final/Deploy_Forecast_Endpoint.md` |
| Flashing | Hardware_BringUp.md §1–2 (backup → flash min_spiffs → restore) |
| Open decision | DEMO-mode contactor test approval (the 207 V limit and the comm-loss policy were decided and implemented in Run 6 — see below) |
| Phone check | Install `Final/SmartCharge-1.4.0.apk` and look at Arabic rendering on Android (not checked here) |

### ✅🔧 Done in software, needs hardware validation (Run 6 — `Run6_Report.md`)
| Decision / item | Software state (evidence) | Hardware validation still needed |
|---|---|---|
| **Undervoltage policy** (replaces 207 V): pause < 195 V for 10 s, resume ≥ 200 V for 30 s via the single auto-resume gate, configurable, ≤ 190 V rejected | Firmware `core/UndervoltagePolicy.h` + `AutoResume.h`, NVS `uvStopV/uvStopS/uvResV/uvResS`, `SET_CONFIG`, serial `uv`, status JSON; host test `test_undervoltage` 32/32; Simulator presets (Egyptian evening ~205 V charges, dip → pause/resume, brownout pauses before the 190 V trip); Flutter tests; firmware compiles | `meter test vscale` bench check (Hardware_BringUp §7 note) and, with supervision, a variac test; real Egyptian evening sessions |
| **Comm-loss policy**: session continues locally, remote commands rejected `OFFLINE`, RAM buffer 120 × 16 B (1,920 B) synced on reconnect, `RECONNECTED` | Firmware `core/CommLink.h`, gate in protocol/REST/cloud, sync via WebSocket/hello/cloud; backend stores the buffer (84/84); host test `test_comm_link` 26/26; app banners + Simulator card stop while offline | Wi-Fi off/on during a (relay-disabled) session: Hardware_BringUp §3 row "Comm-loss" |
| **Task stack watermark** (`uxTaskGetStackHighWaterMark`) | `[stat] stackFree …` + `device.stack` in status JSON for anomaly/metering/cloud/rfid/loop; static check `test_run6_firmware.py`; compiles | Read the values on the device (Hardware_BringUp §7) |

### 🔧 Needs hardware validation (the only open software-independent work)
| Item | Bring-up step |
|---|---|
| Flash the v1.5.0 firmware (backup → flash min_spiffs → restore), then remote STOP while Wi-Fi is off/on (STOP accepted, START rejected `OFFLINE`) | §1–3 |
| Install `SmartCharge-1.5.0.apk` on the phone, check Arabic rendering and the ≈ labels | — |
| DEMO-mode contactor test (needs the owner's approval of a separate hardware-safety plan) | §4 |
| Boot with min_spiffs, partition report, NVS preserved | §2 |
| TFT/RFID regression, `loadManagement DISABLED`, `ct = SCT-013-100` | §3 |
| Relay (done earlier) and contactor coil test with mains safety procedure | §4 |
| SCT-013-100: no external burden, bias ≈ 1.65 V, idle noise floor, signal at 16/20 A | §5 |
| Calibration constants (V, I) vs reference meter, ±2 % | §6 |
| Edge AI on device: inference time (`stepUs`), free heap, stack watermark (now reported, Run 6), 10 warnings per SIM pass | §7 |
| REAL EV-only data collection and retraining | §8 |
| Real behaviour at Egyptian evening voltage (~200–210 V, must charge normally since Run 6), undervoltage pause/resume and comm loss | §3, §7 note / field |

## D. Full system verification (commands and actual results)
```
cd D:pp\edge_ai ; EDGE_AI_SLOW=1 python -m pytest -q tests        -> 63 passed (incl. full retrain reproduces model v1)   [reports/final_pytest.log]
firmware/test (g++): anomaly 51/51 · load manager 20/20 · relay logic 69/69 · power calc 4/4 · CT config 10/10   [reports/final_native.log]
cd D:pp\cloud ; npm test                                          -> 83/83   [reports/final_cloud.log]
cd D:pp\smartcharge ; flutter analyze                             -> No issues found!
flutter test                                                         -> +248 ~1: All tests passed!  (1 skipped = visual-QA capture tool, run separately)
flutter test test/qa/screens_capture_test.dart --dart-define=CAPTURE=true -> 120 screenshots + qa_report.json (0 layout errors; 7 teardown-only "ValueNotifier used after dispose" messages from the capture harness)
arduino-cli compile (sketch.yaml, min_spiffs)                        -> EXIT 0, 1,361,083 B flash (69 %), 91,520 B RAM   [reports/fw_build_run5.log]
arduino-cli compile --fqbn esp32:esp32:esp32 (default partition)    -> fails with the intended #error   [reports/fw_build_run5_default_partition.log]
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1  -> 57.1 MB, sha256 d64f397e7c26c0f21a131fa0f40cc63f8b70f4727f6dc55ef211ed8afc327a5e (copied to Final/SmartCharge-1.4.0.apk; not installed on a phone)
flutter build web --release                                          -> built
```
No test was skipped to make a suite pass and no assertion was weakened. Changed expectations, with reason: `edge_ai_test` replay warnings 13 → 10 (new shipped model, equals the C result); C `rule SAG vstd` positive case uses 6 V dips (threshold now 2.0 V). The "isolation" suites listed above all ran inside these totals.

## Not claimed
Nothing was measured on hardware; no inference time, heap, noise floor or calibration constant is reported as measured. Gemini was not called live. The backend was not deployed. Arabic rendering on a physical Android phone was not checked.
