# Run 5 — Final Readiness (make the project ready to demo and hand in)

## Role
Act as a Senior Embedded Systems Engineer, QA Lead, and Technical Writer.

## Prerequisite
Run 4 is complete. Read all reports in `D:\app\Edge AI\` (Run1–Run4) and `D:\app\handoff.md`. Verify each run's deliverables exist and tests pass before starting.

## Objective
Close every open item from Runs 1–4, verify the whole system end to end, and deliver a project that is **ready to demo, defend, and bring up on hardware** — without flashing, sending hardware commands, or deploying.

---

## Phase A — Close Open Items
1. **Partition scheme.** Firmware needs `min_spiffs`.
   - Measure the filesystem usage (web assets, Card Directory, config) and confirm it fits the `min_spiffs` filesystem size with margin. If it does not, fix it (compress/move assets) — report numbers.
   - Make the partition setting explicit in the build config (PlatformIO `board_build.partitions` / Arduino FQBN), so builds are reproducible.
   - Changing partitions erases the filesystem: add a **Card Directory + config export/import** (Serial or web) and document backup → flash → restore.
   - Confirm NVS data (Wi-Fi, etc.) handling across the change and document it.
2. **EV current sensor — CONFIRMED by the user: SCT-013-100, label "100A/1V".**
   - This is the **voltage-output** variant: **1 V RMS at 100 A**, **internal burden resistor**. Nominal scale = **100 A per V RMS** (before calibration).
   - **No external burden resistor** must be assumed or required. Remove/disable any code, docs, or schematics that assume the 50 mA current-output variant or an external burden; report every place changed.
   - Correct all docs that say SCT-013-050 for the EV channel.
   - ADC: output must ride on a mid-supply bias (~1.65 V) for ESP32 ADC1. At 16–20 A the signal is only ~0.16–0.20 V RMS (~0.45–0.57 V peak-to-peak), so document the resolution/noise floor, use ESP32 ADC calibration (eFuse/esp_adc_cal), sufficient samples per RMS window, and offset removal.
   - Set the `current_while_off` and idle-current thresholds above the measured/estimated noise floor; state that low-current (< ~1 A) accuracy is limited.
   - Keep the sensor model a single config value (default = SCT-013-100 100A/1V) so a different sensor can be configured later.
   - Show the configured model and scale on the calibration screen and in the report.
   - This is the **only** current sensor (EV line, GPIO34). There is **no house sensor** — verify Run 4 removed every house-sensor assumption from firmware, app, Twin, anomaly model, and docs.
3. **ACN-Data.** If `ACN_API_TOKEN` is set, rerun the Run 3/4 pipeline with real EV sessions and report metric changes. If not, leave synthetic and state it.
4. **Forecast endpoint.** Prepare deployment (config, migration, rollback steps) but **do not deploy**. List the exact command for the user to run after approval.

## Phase B — Visual QA (all screens)
- Build the web version and use Playwright (install if missing) or Flutter golden/integration screenshots to capture **every screen** in Arabic (RTL) and English, at phone (390×844) and tablet sizes, light and dark if supported.
- Check: overflow, clipped text, RTL alignment, missing translations, badge visibility (`SIMULATED`, `ESTIMATE`, `UNCALIBRATED`, `DEFAULT — NOT USER DATA`), the persistent simulation banner.
- Fix issues, re-screenshot, save before/after in `D:\app\Edge AI\screenshots\`.

## Phase C — End-to-End Demo Mode
One-tap **Demo Scenario** in the Simulator for the graduation defense (all `SIMULATED`, Simulator only), narrated by on-screen captions:
1. RFID authorized → ready → charging 16 A.
2. Egyptian summer evening: house AC load rises, voltage sags to ~205 V (not flagged — normal).
3. House + EV exceeds limit → load management pauses, then resumes with hysteresis (shown as a `SIM`-only feature; the real box has no house sensor).
4. Segment-cliff warning: this session would push the month past 650 kWh, with EGP impact.
5. AI assistant (or manual fallback if Gemini unavailable) plans "80% before 7 AM" → approval button → virtual execution, Twin vs Simulator comparison.
6. Overcurrent creep injected → ML early warning before the rule threshold.
7. Power outage → restore behavior shown.
8. Session summary: energy, cost, events.

Deterministic (fixed seed), time-accelerated, ~3–5 minutes, restartable. Add a widget/integration test that runs it to completion.

## Phase D — Full System Verification
- Run every suite: firmware native tests, firmware build (with the explicit partition), Python, backend, Flutter unit/widget/integration, static analysis, release APK and web builds.
- Re-run all isolation tests: nothing from `SIM`, AI, or anomaly paths can reach GPIO/relay/contactor.
- Fix regressions. No test may be skipped or weakened to pass; report any that cannot pass and why.

## Phase E — Hardware Bring-Up Kit (for the user to execute)
Write `D:\app\Edge AI\Hardware_BringUp.md` (Arabic with English terms), step by step, each step with expected result and a blank "actual result" field:
1. Backup Card Directory/config.
2. Flash with the correct partition (exact command), restore backup.
3. Boot and self-test checks (TFT, RFID) — regression of already-verified features.
4. Relay test without contactor, then contactor coil test **with mains off / per safety procedure**.
5. Sensor checks: EV SCT-013-100 100A/1V (internal burden — no external resistor), bias ~1.65 V, ADC idle readings / noise floor, ZMPT adjustment.
6. Calibration against a reference meter (multimeter / clamp meter), recording constants.
7. Edge AI on device in `SIM` mode: measure inference time, free heap, task stack watermark → fill the report table.
8. Switch to `REAL`, collect normal sessions, retraining procedure (Run 3 Phase I).
Include safety warnings for mains work; never instruct live-mains work alone.

## Phase F — Documentation and Hand-In Package
In `D:\app\Edge AI\Final\`:
- `README.md` — what the system is, how to build, run, demo (Arabic + English).
- `Architecture.md` — diagrams (Mermaid): hardware, firmware modules, data flow Simulator/Twin/AI/Edge AI, isolation boundary.
- `Results.md` — report-ready tables: anomaly per-class metrics (baseline vs ML), false-alarm rate, forecast vs baseline, tariff/bill validation, memory budget, test counts — every number traceable to a run report or test output.
- `Limitations_and_FutureWork.md` — honest list (synthetic anomalies, public/modeled data, uncalibrated sensors, no Control Pilot, NILM, etc.).
- `User_Manual_AR.md` — Arabic user guide for the app and the box.
- `CHANGELOG.md` and a bumped app version; copy the release APK into `Final\`.

## Phase G — Final Report (`D:\app\Edge AI\Final_Readiness_Report.md`)
A readiness checklist with three columns, every item filled:
- **Done & verified in software** (with test/command evidence)
- **Needs the user** (bills / meter readings, ACN token, deploy approval, flashing)
- **Needs hardware validation**

Do not claim anything not actually performed.

## Execution Rules
- Back up every file before changing it (`_backup_pre_run5_final_<date>\`).
- Reuse existing code; no rewrites of working parts.
- Never flash the ESP32, send hardware commands, or deploy.
- Never invent measurements, user data, or prices.
- If blocked, finish everything else and list the blocker in the checklist.
- Implement, test, then report.
