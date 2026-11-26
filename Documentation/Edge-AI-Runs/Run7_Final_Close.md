# Run 7 — Final Fixes, Bill Calibration, Deploy, Software Freeze

## Role
Senior Embedded Systems Engineer, Backend/Flutter Developer, Release Manager.

## Prerequisite
Project root: `D:\app`. Read first: `D:\app\handoff.md`, `D:\app\Edge AI\Run6_Report.md`, `Final_Readiness_Report.md`, `Final\Deploy_Forecast_Endpoint.md`.
Back up every file before changing it to `D:\app\_backup_pre_run7_final_<date>\`.
Do the parts IN ORDER. Do not stop after a plan.

---

## Part 1 — STOP is always accepted
- A STOP command from any source (card, serial, app, cloud) must ALWAYS be accepted and executed, including while OFFLINE — it only moves the system to a safe state.
- While OFFLINE, reject only START, resume, and configuration/control changes.
- Update firmware, `handoff.md`, policy doc, user manual, tests (remote STOP accepted offline; remote START rejected offline).

## Part 2 — Bill calibration with "تقريباً" labels
Real data: ONE bill — July 2026, postpaid, 352 kWh, paid 462.0 EGP (already in `D:\app\edge_ai\config\egypt_household_profile.json`).

- Use ONE label for every non-measured number in the app: **"تقريباً"** (Arabic) / **"≈ Approx."** (English). Replace ESTIMATE, DEFAULT — NOT USER DATA, PRESS-REPORTED, etc. with it. Keep `SIMULATED` and `UNCALIBRATED` unchanged (different meaning).
- Tariff (Egyptian segmented rule):
  - Before 2026-08-01: 0–50 @0.68, 51–100 @0.78, 0–200 @0.95, 201–350 @1.55, 351–650 @1.95, 651–1000 @2.10 (all kWh), >1000 per existing table.
  - From 2026-08-01 (current, ≈): 0–50 @0.68, 51–100 @0.87, 0–200 @1.00, 201–350 @1.73, 351–650 @2.18, 651–1000 @2.35 (all kWh), >1000 @2.89 (all kWh).
- Fixed monthly charges ≈ **35.6 EGP** (462.0 − 426.4 from the July bill).
- Test: the July bill reproduces **462.0 EGP** with the pre-August table.
- Calibrate the Egyptian household model to July = 352 kWh with Cairo temperature (Open-Meteo); generate approximate kWh for the other months, stored **separately** from real bills; use them for the monthly forecast.
- Appliances, residents, EV battery: reasonable defaults, shown as "تقريباً".
- App: 650 kWh cliff warning with approximate EGP impact.

## Part 3 — Release build
- Bump app version to **1.5.0** (pubspec + Brand.appVersion), update CHANGELOG.
- Run ALL suites: firmware native + compile (min_spiffs), Python, backend, Flutter test + analyze. All must pass; no skipped/weakened tests.
- Build release APK and web; replace `Final\SmartCharge-*.apk` with `SmartCharge-1.5.0.apk`; record sha256.

## Part 4 — Deploy (AUTHORIZED by the owner)
PRE-DEPLOY CHECKS — if any fails, stop and report, do not deploy:
1. All suites green (Part 3).
2. Logged in to the hosting CLI; correct target project (print name/ID only, never secrets).
3. Record the currently deployed version + a working rollback command.
4. Required env vars exist on the server (names only): DB, auth/device secret, GEMINI key (missing → assistant uses fallback; note it).
5. DB schema vs code: additive migrations only, tested first if possible; nothing destructive.
6. Bundle rebuilt from current code, sha256 recorded, local smoke test passes.
7. Backend URL inside the APK/web build = the URL being deployed (rebuild if not).
8. Backend is backward compatible with the firmware currently on the device.

Deploy following `Final\Deploy_Forecast_Endpoint.md`.

POST-DEPLOY CHECKS on LIVE:
health 200 · no auth 401 · SIM-origin 403 · valid auth accepted · remote STOP accepted · forecast returns "≈" labeled value · tariff/bill calc matches local tests (July bill = 462.0) · assistant answers or reports fallback · malformed input rejected · existing endpoints used by the current app and firmware still work · offline-buffer ingest works · no new errors in logs for 5 minutes.
If ANY check fails: roll back immediately, re-verify with the same checks, report why.

## Part 5 — Software freeze and hand-in
- Update `Edge AI\Final\`: README, Architecture, Results (all numbers traceable), Limitations_and_FutureWork, User_Manual_AR, CHANGELOG, Deploy doc (with live URL and deployed version), APK 1.5.0.
- Update `handoff.md` with final status and the deployed version.
- Create a frozen snapshot `D:\app\_release_v1.5.0_<date>\` (source of firmware, app, backend, edge_ai, docs; no secrets, no build caches) plus a `MANIFEST.txt` with file hashes. If the project is a git repo, also commit and tag `v1.5.0` (no push unless a remote is already configured and authorized).
- Final `Final_Readiness_Report.md`: software section marked **FROZEN v1.5.0**; remaining items only under "Needs hardware validation" (and anything genuinely blocked).

## Report
Write `D:\app\Edge AI\Run7_Report.md`: fixes, bill calibration results (approximate monthly kWh table), tests with actual results, all pre/post-deploy checks, versions before/after, bundle hash, APK hash, rollback status, snapshot path.

## Rules
- Never flash the ESP32, never send hardware commands, never publish to an app store, never print or commit secrets.
- No destructive database changes.
- If blocked, finish everything else and report the blocker clearly.
- Implement, test, deploy, verify, freeze, report.
