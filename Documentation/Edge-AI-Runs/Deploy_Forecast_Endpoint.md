# Backend deployment — Run 7 (v1.5.0): prepared, NOT deployed

**Status 2026-10-28:** the owner authorized the deploy, but **pre-deploy check 2 failed** — the hosting CLI (`neonctl`) on this PC is
not logged in, and the brief says "if any check fails, stop and report, do not deploy". Nothing on the live backend was changed.

| | |
|---|---|
| Live URL | `https://br-ancient-butterfly-b94k3ia3-smartcharge.compute.c-7.eu-central-1.aws.neon.tech` |
| Target | Neon project `smartcharge-cloud` (`lingering-block-27400561`, aws-eu-central-1), branch `br-ancient-butterfly-b94k3ia3`, function `smartcharge` |
| **Live version (unchanged)** | deployment **#1**, 2026-10-13 01:16 UTC, runtime nodejs24 — zip = `cloud/function.zip` (sha256 `5d0d51e4f03f0d32eea430b073538455dfc4bb529a281d33ae18bbcc2e0e0ade`, copy in `.deploy/rollback_deployment1_20261013/`). `/api/health` 200; `/api/app/forecast`, `/api/app/bill` 404 (not in #1) |
| Prepared version | Run 7 bundle `.deploy/fn_run7/index.mjs` (esbuild 0.24.0, ESM, node22, `createRequire` banner), sha256 `eff7151064015f2256f31465d80ffdf9d5eb9f5a0163a89d7dd01d348784bbfe`; zip `.deploy/smartcharge-run7.zip` sha256 `15f3f16c9aca355b1b2410790c11bde0bd67538c5c122569bb058db8c5750cdf` |

## What the new bundle adds (all tested, `npm test` 90/90)
- Run 1: `POST /api/app/command` rejects `origin` ≠ `REAL` (403 `SIM_ORIGIN_REJECTED`).
- Run 2/3: `POST /api/app/assistant` (Gemini intent extraction; without `GEMINI_API_KEY` → fallback), `POST /api/app/forecast`, Mission Control routes.
- Run 6: device sync stores the offline buffer (`telemetry_samples`) + `RECONNECTED` event.
- Run 7: `POST /api/app/bill` `{month, kwh}` (Egyptian tariff, July 2026 / 352 kWh → **462.0 EGP**), forecast response carries a ≈ month-end `bill` block, forecast label `≈ Approx.`.
Device routes (`/api/device/register|sync|pair-code`) keep their contract → compatible with the firmware on the ESP32 (CloudLink, 2026-10-13).

## Pre-deploy checks (Run 7)
| # | Check | Result |
|---|---|---|
| 1 | All suites green | **PASS** — firmware native (7 suites) + compile EXIT 0, Python 71/71, backend 90/90, Flutter 267 + capture, analyze clean |
| 2 | Logged in to the hosting CLI; correct target | **FAIL** — `neonctl` not authenticated (needs the owner's browser login). The session's Neon connector can read the project (name `smartcharge-cloud`, id `lingering-block-27400561`, function `smartcharge`) but can only take the zip inline (≈ 680 KB base64) — not usable for this bundle |
| 3 | Current version + rollback | PASS — deployment #1; rollback = redeploy `cloud/function.zip` (command below) |
| 4 | Env vars (names only) | `REGISTRATION_KEY` set; `DATABASE_URL` injected by Neon; **`GEMINI_API_KEY` missing → assistant fallback** |
| 5 | DB schema vs code | PASS — every table/column/index of `schema.sql` + `migrations/002_mission_control.sql` already exists live; **no migration** |
| 6 | Bundle from current code + local smoke | PASS — sha256 above; `node .deploy/check_run7.mjs` 8/8 (health 200; bill/forecast/command/state/overview without token 401; bad JSON 400; unknown 404) |
| 7 | Backend URL in APK/web | PASS — both built with `--dart-define=CLOUD_URL=<live URL>` (string found in `libapp.so` and `main.dart.js`) |
| 8 | Backward compatible with the firmware on the device | PASS — device routes unchanged (core tests) |

Post-deploy checks: **not run** (no deploy). Rollback: **not needed** (live unchanged).

## Owner: deploy (PowerShell)
```
npx --yes neonctl@8.11.3 auth
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\fn_run7 --no-bundle
```
(Environment variables are inherited from the current version; no new ones. Optional: set `GEMINI_API_KEY` on the function for the live assistant.)

## Post-deploy checks to run on LIVE
```
$env:CLOUD_URL="https://br-ancient-butterfly-b94k3ia3-smartcharge.compute.c-7.eu-central-1.aws.neon.tech"; $env:REGISTRATION_KEY="…"; node D:\app\cloud\test\live_smoke.mjs
```
plus by hand: `POST /api/app/bill {"month":"2026-07","kwh":352}` with an app token → `totalEgp` 462.0; `POST /api/app/forecast` → `labels[0]` "≈ Approx."; remote `STOP_CHARGING` → 200 pending; `origin:"SIM"` → 403; no token → 401; malformed JSON → 400; a device sync with an `offline` block → 200; no new errors in the function logs for 5 minutes.
If any fails → roll back immediately.

## Rollback
```
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\rollback_deployment1_20261013\function.zip --no-bundle
```
(If the CLI does not accept a zip as `--src`, unzip it to a folder first and pass the folder.) No migration to undo.
Risk note: after deployment, app versions that send `origin` other than `REAL` are rejected; apps ≥ 1.1 send `REAL`; missing origin is still accepted.
