# Backend deployment — PREPARED, NOT DEPLOYED (2026-11-27)

Live today: Neon function `smartcharge`, **deployment #3** (bundle `fn_compliance_20261117`, sha256 `1495c8fd…`,
`GEMINI_API_KEY` set). Nothing below has been executed. Deploy only with the owner's approval.

## What the new bundle adds
| Change | Effect |
|---|---|
| AI proposals de-energize only | `RESUME` (and `START`) proposals refused: `RESUME_REQUIRES_USER` / `START_REQUIRES_LOCAL_RFID` |
| `evidence` + `claimGuard` on every agent reply | provenance per data source; battery-% claims the user did not make are corrected |
| Telemetry fields | `relayOutput`, `relayBlock`, `voltageSensor`, `gridMeasured` passed through (firmware 1.7.0) |
| No schema change | telemetry is `jsonb` — **no migration** |
| No new env variables | `REGISTRATION_KEY`, `GEMINI_API_KEY`, `AGENT_ACTIONS_MODE` unchanged |

## Bundle
| | |
|---|---|
| Path | `D:\app\.deploy\fn_20261127\index.mjs` (+ `package.json` `{"type":"module"}`) |
| Built with | `npx --no-install esbuild@0.24.0 index.mjs --bundle --platform=node --format=esm --target=node22 --banner:js="import { createRequire } from 'module'; const require = createRequire(import.meta.url);"` (from `cloud/`) |
| sha256 | `c225b1652fd6f37c74b9d391e0016bffb2129df5b91f2924f7d2ea0b33432ef0` (3,114,559 B) |
| Local smoke | `node D:\app\.deploy\check_20261127.mjs` → **10/10 PASS** (health 200; 5 app routes without token 401; malformed JSON 400; array body 400; 413; 404) |
| Tests | `cd cloud && npm test` → 112/112; `node scripts/e2e_demo.mjs` → 17/17 (local server, simulated wallbox, scripted model) |

## Owner commands (PowerShell) — run only when you decide to deploy
```
npx --yes neonctl@8.11.3 auth
```
```
npx --yes neonctl@8.11.3 functions get smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3
```
(note the current deployment number and that `GEMINI_API_KEY` / `REGISTRATION_KEY` are listed)
```
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\fn_20261127 --no-bundle
```
```
npx --yes neonctl@8.11.3 functions get smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3
```
No `--env`: the existing variables are expected to be kept (that is how #2 → #3 behaved for `REGISTRATION_KEY`).
**Check after deploying that `GEMINI_API_KEY` is still listed**; if not, set it again with
`--env GEMINI_API_KEY=<your key>` (type the key yourself; never paste it into chat or a file).
Verify the flags first with `npx --yes neonctl@8.11.3 functions deploy --help`.

## Post-deploy checks (tell me when deployed; I will run them)
1. `GET <url>/api/health` → 200.
2. Unauthenticated app routes → 401 (same list as the local smoke).
3. WB-001 (fw 1.7.0) syncing: `/api/app/state` shows `device.hw.relayOutput`, `relayBlock`, `voltageSensor`.
4. App 1.8.0 Mission Control: an answer shows the "Data used:" chips; asking it to *resume* is refused.

## Rollback
```
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src D:\app\.deploy\fn_compliance_20261117 --no-bundle
```
(previous bundle, sha256 `1495c8fd…`; keeps the environment variables).

## Local demo without deploying
```
cd D:\app\cloud
node scripts/local_server.mjs --fake-model --mode simulate
```
In-memory database, `http://127.0.0.1:8787`, scripted offline model (or a real one if `GEMINI_API_KEY` is set
in your shell). The Flutter app accepts `http://` only for localhost. Full scripted run: `node scripts/e2e_demo.mjs`.
