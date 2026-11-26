# Run 7 Report — Final fixes, bill calibration, deploy attempt, software freeze (v1.5.0)

Date: 2026-10-28 · Backup before the first edit: `D:\app\_backup_pre_run7_final_20261028\` (417 files: firmware sketch/src/test/docs/tools, app lib/test/docs/assets/pubspec, backend lib/test/migrations/api/scripts/index/package/schema/README, edge_ai training/tests/config/models/docs, docs, handoff, `Edge AI` docs; the replaced `SmartCharge-1.4.0.apk` was moved there too).
**Nothing was flashed, no hardware command was sent, nothing was published to a store, no database row or schema was changed, no secret was printed. The backend was NOT deployed** (pre-deploy check 2 failed — §4).

## 0. Versions before → after
| Component | Before (Run 6) | After (Run 7) |
|---|---|---|
| App | 1.4.0+5 (`SmartCharge-1.4.0.apk`, sha256 d64f397e…) | **1.5.0+6** (`Final/SmartCharge-1.5.0.apk`, sha256 `2571f00c7798313678ee227d2a8ab5938c33c613b63e93540614cda652a3f882`, 57.2 MB) |
| Firmware build | Run 6, 1,373,199 B / 93,768 B RAM | Run 7, **1,373,203 B (69 %) / 93,768 B** (`firmware/build_run7`, compile only) |
| Firmware on the ESP32 | CloudLink build 2026-10-13 | unchanged (not flashed) |
| Backend live | Neon function `smartcharge` deployment **#1** (2026-10-13) | **unchanged — deployment #1** |
| Backend prepared | Run 5 bundle `fn_run5` (0d1fb640…) | Run 7 bundle `.deploy/fn_run7/index.mjs` sha256 **`eff7151064015f2256f31465d80ffdf9d5eb9f5a0163a89d7dd01d348784bbfe`** |

## 1. Part 1 — STOP is always accepted
- Firmware `core/CommLink.h`: `isSafeStopCommand()` (`STOP_CHARGING`, REST `/api/charging/stop`) and `CommLink::remoteCommandAllowed(cmd)` = ONLINE **or** STOP. `WallboxController::remoteGate()` uses it, so STOP passes in OFFLINE and RECONNECTED from every remote path (WebSocket, HTTP `/api/v1/cmd`, REST, cloud — including cloud commands delivered in the first sync after an outage). Card stop and serial console were never gated. START, RESUME, SET_CONFIG, CLEAR_FAULTS, PAUSE, REQUEST_AUTHORIZATION stay rejected `OFFLINE`. Comments updated in `Protocol.*`, `ApiServer.*`, `CloudLink.h`, `WallboxController.h`.
- App Simulator mirrors it: remote STOP accepted while the virtual link is lost; everything else rejected `OFFLINE` (was `NOT_CONNECTED`); rejection text "Only STOP is accepted remotely…".
- Backend: already queues STOP for an offline device (new test proves it; SIM origin still 403).
- Docs: `handoff.md` §3b, `firmware/docs/SUPPLY_AND_COMM_POLICY.md`, `smartcharge/docs/ESP32_PROTOCOL.md` §5.9, `Final/User_Manual_AR.md` §3.6, `Hardware_BringUp.md` §3 comm-loss row.
- Tests: `test_comm_link` +10 checks (remote STOP accepted offline / REST route / RECONNECTED; remote START, resume, config, pause, auth rejected offline; empty/unknown names not STOP; accepted again after sync) → 36/36; Dart "Run 7: remote STOP accepted while offline, remote START rejected while offline"; Python static `test_firmware_stop_always_accepted_static`; backend "remote STOP is queued … while it is offline".

## 2. Part 2 — Bill calibration and "تقريباً / ≈ Approx."
**Tariff.** `ElectricityTariff.egyptPreAug2026` (0.68/0.78 | 0.95/1.55/1.95 | 2.10 | 2.58) = `TariffBook.apr2026Press`, verification *VERIFIED WITH YOUR JULY 2026 BILL*; `egyptCurrentApprox` (0.68/0.87 | 1.00/1.73/2.18 | 2.35 all kWh | 2.89 all kWh) = new `TariffBook.aug2026Current`, auto-selected from 2026-08, labeled ≈. The earlier "EgyptERA Aug 2026" reconstruction is manual-only (conflicting); the stored legacy id of the Run 4 brief table maps to the current table. Fixed monthly charges ≈ **35.6 EGP** (`TariffBook.approxFixedChargesEgp`) unless the user enters a fee. Same tables in `edge_ai/training/egypt_tariff.py` and `cloud/lib/tariff.js` (+ `POST /api/app/bill`, forecast `bill` block).

**July bill check:** 352 kWh → 200×0.95 + 150×1.55 + 2×1.95 = **426.4 EGP** + 35.6 = **462.0 EGP**, error **0.00** (Dart, Python and backend tests).

**Calibration** (`edge_ai/training/bill_calibration.py`, Cairo hourly temperature Open-Meteo ERA5 2025-11-01 … 2026-10-24, cached `data/raw/open_meteo/cairo_archive_2025_11_2026_10.json`): the household model with ≈ defaults gives 679.5 kWh for July 2026 → one scale factor for base + AC **k = 0.5002** (one bill cannot separate them; heater kept) → July = 352.0 kWh.

| Month | T mean °C | ≈ kWh | ≈ bill EGP (table of that month + ≈ 35.6) |
|---|---|---|---|
| 2025-11 | 22.5 | 167.7 | 194.91 |
| 2025-12 | 17.2 | 161.6 | 189.12 |
| 2026-01 | 16.1 | 167.3 | 194.53 |
| 2026-02 | 18.6 | 147.8 | 176.01 |
| 2026-03 | 17.9 | 162.1 | 189.59 |
| 2026-04 | 22.7 | 178.7 | 205.36 |
| 2026-05 | 26.0 | 240.6 | 288.53 |
| 2026-06 | 30.0 | 293.1 | 369.91 |
| **2026-07 (real bill)** | 31.3 | **352.0** | **462.0** |
| 2026-08 | 31.4 | 358.1 | 512.76 (current ≈) |
| 2026-09 | 28.9 | 270.0 | 356.70 (current ≈) |
| 2026-10 (24 days of weather, scaled) | 24.4 | 192.0 | 227.60 (current ≈) |

Stored **separately** from the real bill: `edge_ai/config/egypt_monthly_kwh_approx.json`, `smartcharge/lib/egypt/approx_monthly_kwh.dart`; report `edge_ai/reports/bill_calibration_run7.json`. The app uses them as the household kWh of the billing month (`AppSettings.householdKwhFor`) → cost tracker → monthly forecast, until the user enters a value or meter readings. With one bill there is no validation month: everything except July is model output.

**Defaults shown as ≈:** residents 4, 2 × 1.5 HP AC, water heater 1.5 kW, EV battery 40 kWh (Python default; app profile hint), charger 16 A, fixed charges 35.6 EGP. The owner's July bill is the app's default household profile (postpaid) until a profile is saved — the JSON profile itself is unchanged (only the user's real bill).

**One label.** `kApproxEn = '≈ Approx.'`, `kApproxAr = 'تقريباً'`; `badge.estimate/default/notMeasured`, `DataBadge` (older ESTIMATE / ESTIMATED / DEFAULT — NOT USER DATA / PRESS-REPORTED labels render as the approx label), tariff verification labels, profile provenance, assistant texts, "Household (≈)", dashboard tag "≈", forecast model labels (`forecast_v1/v2.json`, Dart, JS, training scripts), Python `LABEL_DEFAULT`. SIMULATED and UNCALIBRATED unchanged. Protocol wire values (goal `ESTIMATE`, `NO_POWER_ESTIMATE`) are not labels and were kept.

**650 kWh cliff.** `Cliff650` (domain) + `Cliff650Card` on the Cost tab when the projected month is within 50 kWh of 650 or above: "Above 650 kWh the WHOLE month is billed at 2.35/kWh"; first kWh above 650 adds ≈ **416.35 EGP**; above 650 it also shows the ≈ extra vs. staying in the 351–650 segment, and the kWh left.

## 3. Part 3 — Release build and tests (actual results)
```
firmware/test (g++)                         comm_link 36/36 · undervoltage 32/32 · anomaly 51/51 (with SIM stream) ·
                                             load_manager 20 · relay_logic 69 · power_calc 7 (bench window
                                             sensor_dump_rewired.csv) · ct_config 10        [edge_ai/reports/native_run7.log]
arduino-cli compile (sketch.yaml → min_spiffs) → EXIT 0, 1,373,203 B (69 %), 93,768 B RAM   [reports/fw_build_run7.log]
cd edge_ai ; EDGE_AI_SLOW=1 python -m pytest -q tests → 71 passed, 0 skipped   [reports/pytest_run7.log]
cd cloud ; npm test                          → 90/90 (6 new in run7.test.js)    [reports/cloud_test_run7.log]
cd smartcharge ; flutter analyze             → No issues found!                 [reports/flutter_analyze_run7.log]
flutter test                                 → +267 ~1: All tests passed!       [reports/flutter_test_run7.log]
flutter test test/qa/screens_capture_test.dart --dart-define=CAPTURE=true → passed, 120 screenshots
                                               (Edge AI/screenshots/run7/, qa_report.json)   [reports/flutter_capture_run7.log]
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=<live> → 57.2 MB,
   sha256 2571f00c7798313678ee227d2a8ab5938c33c613b63e93540614cda652a3f882  [reports/apk_build_run7.log]
flutter build web --release --dart-define=CLOUD_URL=<live> → built, version.json 1.5.0+6   [reports/web_build_run7.log]
```
The one "skipped" Flutter test is the capture tool, which only runs with `CAPTURE=true`; it was run separately and passed — nothing is left unexecuted. Native check counts equal Run 6 when the data inputs are passed (without them anomaly 46 / power calc 4).

**Changed test expectations (each caused by a Run 7 decision, none weakened):** `ESTIMATE`/`تقديرية` → `≈ approximate`/`≈ Approx.`/`تقريباً` (label decision: assistant controller, planner, assistant screen, edge-AI forecast labels and badge key, Python `test_models`, backend forecast tests); tariff numbers 0.98/1.15/2.74 → 0.87/1.00/2.89 and +35.6 EGP fixed charges (current table decision: cost tracker, egypt_run4, tariff-default test); August table id → `aug2026Current`; repo profile test now asserts exactly the one real bill (the user added it); cost-tracker tests set household = 0 explicitly to keep testing EV mechanics; Arabic default-label text → تقريباً.
**Fixed along the way:** fixed charges were first derived from the bills under check — that makes any bill "match" by construction; replaced by the constant ≈ 35.6 EGP (caught by the bill-check mismatch test). Run 6 UI issue: the "Undervoltage protection" ListTile lacked its own `Material` (ink invisible; the capture test failed on it) → wrapped. `WallboxController.dispose()` race (notifiers written after dispose by the un-awaited `_detach`) → guarded; the capture harness now runs clean. Model JSON label written as `\u2248` so Python's default-encoding readers keep working.

## 4. Part 4 — Deploy (authorized) — STOPPED at pre-deploy check 2
| # | Pre-deploy check | Result |
|---|---|---|
| 1 | All suites green | PASS (§3) |
| 2 | Logged in to the hosting CLI; correct target | **FAIL** — `npx neonctl@8.11.3 me` / `projects get` return no identity (not authenticated; needs the owner's browser login). The session's Neon connector reads the target (project `smartcharge-cloud`, id `lingering-block-27400561`, branch `br-ancient-butterfly-b94k3ia3`, function `smartcharge`), but its deploy call takes the zip inline: 510,785 B zip = 681,048 B base64 (≈ 470 KB even minified) — not transferable this way. No Neon API key in the environment (names checked only). |
| 3 | Current version + rollback | PASS — deployment #1, 2026-10-13 01:16 UTC, nodejs24; artifact `cloud/function.zip` sha256 5d0d51e4…0ade (copy `.deploy/rollback_deployment1_20261013/`); rollback command in `Final/Deploy_Forecast_Endpoint.md` |
| 4 | Env vars (names) | `REGISTRATION_KEY` present; `DATABASE_URL` injected by Neon; `GEMINI_API_KEY` **missing → assistant fallback** |
| 5 | DB schema vs code | PASS — all 11 tables, their columns and the 7 indexes of `schema.sql` + migration 002 exist live (read-only queries); **no migration needed** |
| 6 | Bundle + local smoke | PASS — sha256 eff71510…84bbfe; `node .deploy/check_run7.mjs` 8/8 (health 200; bill/forecast/command/state/overview without token 401; bad JSON 400; unknown 404) |
| 7 | Backend URL in APK/web | PASS — URL string found in `lib/arm64-v8a/libapp.so` and `build/web/main.dart.js` |
| 8 | Firmware compatibility | PASS — device routes/contract unchanged (core tests) |

Per the brief ("if any fails, stop and report, do not deploy") the deploy was **not** performed. **Post-deploy checks: not run.** **Rollback: not needed** — read-only probe of live: `/api/health` 200, `/api/app/forecast` and `/api/app/bill` 404 (deployment #1). For the authenticated live checks I had prepared a dedicated test device `WB-LIVETEST-R7` (credentials only in the session scratchpad); nothing was written to the database because the deploy did not happen.
**Owner, to finish:** `npx --yes neonctl@8.11.3 auth`, then the deploy, post-check and rollback commands in `Final/Deploy_Forecast_Endpoint.md`.

## 5. Part 5 — Freeze and hand-in
- `Edge AI/Final/`: README (freeze banner, Run 7 summary, build commands with `CLOUD_URL`), Architecture (Run 7 additions), Results (§3 tariff + July bill, §3b calibration table, memory row, §6 Run 7 tests, QA badges), Limitations (one-bill calibration, ≈ tariff, STOP rule, not deployed, Gemini fallback), User_Manual_AR (STOP rule, تقريباً, July bill, 650 kWh card, both tables), CHANGELOG 1.5.0, Deploy doc (status, checks, owner commands, rollback), `SmartCharge-1.5.0.apk` (1.4.0 moved to the backup).
- `handoff.md`: "Final status (Run 7)" + §3b STOP rule.
- `Final_Readiness_Report.md`: software section **FROZEN v1.5.0**; open items only under "Needs hardware validation" and "Blocked" (backend deploy — CLI login).
- Snapshot: **`D:\app\_release_v1.5.0_20261028\`** with `MANIFEST.txt` (sha256 per file); firmware/app/backend/edge_ai sources + docs, no build caches, no `node_modules`, no `.env`, no zips, no scratchpad credentials. `D:\app` is **not a git repository** → no commit/tag.

## 6. Notes
- The calibration rests on one bill; its July fit is exact by construction. Verify the ≈ current tariff and the fixed charges with the first post-August bill (Bill check).
- `edge_ai/reports/egypt_load_model.json` (2021–2025 training dataset) was not regenerated; it still reads UNCALIBRATED, which is correct for that dataset.
- Nothing in this run is measured on hardware.
