# CHANGELOG

## 1.5.0 — Run 7 final close (2026-10-28) · app 1.5.0+6 · firmware 1.0.0-sim (Run 7 build) · backend Run 7 bundle (prepared, not deployed) — SOFTWARE FROZEN
- Firmware: **STOP is always accepted** from every source (card, serial, app WebSocket/HTTP/REST, cloud), also while OFFLINE/RECONNECTED — it only moves the box to a safe state. While offline only START, resume and configuration/control changes are rejected (`OFFLINE`). `isSafeStopCommand()` / `CommLink::remoteCommandAllowed()`; host test `test_comm_link` 26 → 36 checks.
- App: Simulator mirrors the rule (remote STOP accepted offline, START/resume/config rejected `OFFLINE`); rejection text updated.
- Tariff (user decision): table **before 2026-08-01** (0.68/0.78 | 0.95/1.55/1.95 | 2.10 | 2.58) reproduces the July 2026 bill (352 kWh → 426.4 + ≈ 35.6 fixed = **462.0 EGP**); **current table from 2026-08-01, ≈**: 0.68/0.87 | 1.00/1.73/2.18 | 2.35 | 2.89. The earlier EgyptERA reconstruction is manual-only. Fixed monthly charges ≈ 35.6 EGP.
- Bill calibration: Egyptian household model calibrated to the one real bill with Cairo weather (Open-Meteo ERA5) → approximate kWh for Nov 2025 – Oct 2026, stored separately (`edge_ai/config/egypt_monthly_kwh_approx.json`, `lib/egypt/approx_monthly_kwh.dart`), used as the household kWh of the monthly forecast until the user enters a value.
- One label for every non-measured number: **"تقريباً" / "≈ Approx."** (replaces ESTIMATE, DEFAULT — NOT USER DATA, PRESS-REPORTED…); SIMULATED and UNCALIBRATED unchanged. Defaults (residents 4, 2 × 1.5 HP AC, 1.5 kW heater, EV battery 40 kWh, 16 A) shown as ≈.
- App: **650 kWh cliff warning** on the Cost tab with the ≈ EGP impact; owner's July bill is the default household profile.
- Backend: `POST /api/app/bill` (pure tariff computation, app token), forecast response carries a ≈ month-end bill; forecast label ≈ Approx. No DB migration needed (live schema already matches). **Not deployed**: pre-deploy check 2 failed (hosting CLI not logged in); bundle prepared (see Deploy_Forecast_Endpoint.md).

## Run 6 — Pre-flash fixes (2026-10-28) · firmware 1.0.0-sim (Run 6 build), app 1.4.0+5 (unchanged version)
- Firmware: undervoltage policy replaces the 207 V limit (pause < 195 V for 10 s, resume ≥ 200 V for 30 s via the single auto-resume gate, configurable, ≤ 190 V rejected; NVS `uvStopV/uvStopS/uvResV/uvResS`; `SET_CONFIG`; serial `uv`); comm-loss policy (session continues locally, remote commands rejected `OFFLINE`, RAM buffer + sync on reconnect, `RECONNECTED` on TFT); task stack high-water marks in `[stat]` and status JSON. New host tests `test_undervoltage` (32) and `test_comm_link` (26).
- App: Simulator/Twin use the new policy (new preset "Egypt dip < 195 V → pause, auto-resume"; Egyptian evening ~205 V charges normally; brownout pauses before the 190 V trip); virtual card stops a session while the link is lost; Settings → Undervoltage protection; banners LOW SUPPLY VOLTAGE / RECONNECTED; rejections `UNDERVOLTAGE`, `OFFLINE`.
- Backend: stores the buffered samples of the reconnect sync at their original time (+ `RECONNECTED` device event). Not deployed.
- Docs: `handoff.md` corrected (SCT-013-100 internal burden, no house CT, policies, tariff pointer); `firmware/docs/SUPPLY_AND_COMM_POLICY.md`; protocol doc; bring-up kit §3/§7; user manual.

## App 1.4.0+5 · firmware 1.0.0-sim (Run 5 build) — 2026-10-27
### Run 5 — Final readiness
- Firmware: explicit `PartitionScheme=min_spiffs` (`sketch.yaml` + compile-time `#error` guard + boot report of partitions); serial `backup export` / `backup cfg|cal|card` restore (+ `tools/backup_restore.py`, CRC-checked); EV CT model is one config value (`ct`, default **SCT-013-100 100A/1V**, nominal 100 A/V applied to the uncalibrated channel); current-output SCT-013-000 rejected; new host test `test_ct_config` (10 checks).
- App: Demo Scenario (8 narrated steps, deterministic, approval button, Simulator only) with widget test; Sensor & calibration screen; CT list limited to voltage-output variants (default fitted SCT-013-100); simulation banner on all sub-pages; theme font family set explicitly (Arabic glyphs in buttons/app bars); more Arabic strings (dashboard, cost, banners, settings); visual-QA capture tool (`test/qa/screens_capture_test.dart`).
- Docs: hardware bring-up kit (Arabic), SCT-013-100 documentation (no external burden, bias, noise floor), forecast endpoint deployment prepared (not deployed), hand-in package.

### Run 4 — Egypt localization (2026-10-27)
- Hardware correction: one current sensor (EV line); `HOUSE_CT_INSTALLED=0`, GPIO36 not read; load management DISABLED in REAL; EV-only anomaly rules; NaN-house stale-check bug fixed.
- Versioned Egyptian tariff tables, segmented rule, service fee, coded meter, cliff analysis, bill check, meter-reading month-to-date.
- Open-Meteo weather, Egypt household load model (MODELED, uncalibrated), Egyptian dataset, anomaly model v2 (Egyptian false alarms 25.6 → 0.34 / 10 h), forecast v2 decision (baseline shipped) with crossing probabilities.
- Arabic default + RTL, household profile screen, Egyptian grid presets (sag, VA-Protector trip, outage, surge).

### Run 3 — Anomaly detection & Edge AI (2026-10-27)
- UCI dataset pipeline, synthetic anomalies, K-means detector on the ESP32 (advisory, core 1), monthly forecast, Edge-AI screen.

### Run 2 — Conversational assistant (2026-10-26)
- Gemini intent extraction (backend), deterministic Twin planning, approval-only virtual execution, manual fallback.

### Run 1 — Simulator & isolation (2026-10-26)
- Virtual wallbox, SIM/REAL origin, PhysicalCommandGate, backend SIM-origin 403, Twin↔Sim comparison.

### 1.3.0 and earlier
- See `handoff.md` (RFID, TFT, relay, cloud remote access, cost dashboard).
