# Backend — DEPLOYED 2026-11-18 (Neon deployment #2)

Result and live checks: `10_Test_Logs/deploy_20261118/SUMMARY.md`. The text below is the preparation record.

Status 2026-11-17: `neonctl` has no stored credentials on this PC (no `~/.config/neonctl`, no `%APPDATA%\neonctl`). Live backend unchanged = Neon function `smartcharge` deployment #1 (2026-10-13).

| | |
|---|---|
| Bundle (current) | `D:\app\.deploy\fn_compliance_20261117\index.mjs` — current `cloud/` incl. per-channel diagnosis, `CONTACTOR_WELDED` text, 256 KB body limit (413), object-only JSON (400); esbuild 0.24.0, ESM, node22, same banner as Run 7; sha256 `1495c8fdee4e7e6df0a27d2cd68d48b60869854da8bfc868126d0ca2aeb121b1`; 3,113,194 B. Supersedes `fn_final_20261117` |
| Local smoke | `node .deploy/check_compliance.mjs` → 10/10 PASS (health 200; 5 app routes without token 401; malformed JSON 400; array body 400; oversized body 413; unknown route 404) |
| Unit tests | `cd cloud && npm test` → 98/98 (see `10_Test_Report.md`) |
| Migration | none — telemetry is `jsonb`; `telemetry_samples` columns nullable. If one is ever needed: create a Neon branch first, apply and test there |

## Owner commands (PowerShell)
```
npx --yes neonctl@8.11.3 auth
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\fn_compliance_20261117 --no-bundle
```
(Command shape copied from the Run 7 deploy guide, which was prepared but never executed — verify the flags with `npx neonctl@8.11.3 functions deploy --help` before running.)

## Post-deploy checks (tell me when deployed; I will run them)
`GET /api/health` 200 · unauthenticated app routes 401 · app 1.6.0 pairs and shows per-sensor detail · diagnosis does not report `VOLTAGE_CALIBRATION_UNVERIFIED` for WB-001 (its voltage factor is now `REFERENCE`).

## Rollback
```
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\rollback_deployment1_20261013\function.zip --no-bundle
```
