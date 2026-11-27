# SmartCharge cloud relay

Authenticated HTTPS relay between the SmartCharge app and the ESP32 wallbox, so the
phone can monitor/control the wallbox from any network (mobile data, other Wi-Fi).
The ESP32 only makes **outbound** HTTPS requests — no port forwarding.

## Deployment (live)
- Runtime: **Neon Function** `smartcharge` (Node.js 24), project `smartcharge-cloud`
  (`lingering-block-27400561`, AWS eu-central-1), branch `br-ancient-butterfly-b94k3ia3`.
- URL: `https://br-ancient-butterfly-b94k3ia3-smartcharge.compute.c-7.eu-central-1.aws.neon.tech`
  (TLS: Amazon RSA 2048 M01 → Amazon Root CA 1; the ESP32 trusts Amazon Root CA 1–4 + Starfield G2).
- Database: Neon Postgres on the same branch, schema `schema.sql`. `DATABASE_URL` is injected by Neon.
- Secret: `REGISTRATION_KEY` (function env var). Never committed; needed only to provision a wallbox.
- Vercel files (`api/`, `vercel.json`, `lib/http.js`) are kept for an alternative Vercel deployment.

## AI Mission Control (2026-10-25, not yet deployed)
Missions, Digital Twin, diagnosis and the tool-using agent (Google Gemini by default): see `../docs/MISSION_CONTROL.md`.
Requires migration `migrations/002_mission_control.sql`, a **bundled** deploy (depends on `@google/genai`, `@anthropic-ai/sdk`)
and the server-side secret `GEMINI_API_KEY`. Real-model check (opt-in): `npm run test:gemini-live`.
Env: see `.env.example`.

### AI is advisory only (2026-11-26)
- Keys are read only from the function environment (`GEMINI_API_KEY`, or `ANTHROPIC_API_KEY` with
  `AGENT_PROVIDER=anthropic`). No key → the agent answers `AI_UNAVAILABLE`; missions, Digital Twin and
  diagnosis keep working. Keys never reach the app, the ESP32, responses or the audit log.
- The agent can propose **STOP / PAUSE only** (user approval in the app, backend checks, then the ESP32
  checks again). START needs an RFID tap at the wallbox; RESUME is a direct user action in the app.
  `proposeAction` refuses both (`START_REQUIRES_LOCAL_RFID`, `RESUME_REQUIRES_USER`) and the firmware
  (≥ 1.7.0) refuses any `ai-`-prefixed command other than STOP/PAUSE (`firmware/.../core/CommandOrigin.h`).
- Every agent reply carries `evidence` — one item per data source the tools actually used, with provenance
  `REAL` (measured, calibrated) · `UNVERIFIED` (measured, CT not calibrated) · `SIMULATED` (Digital Twin /
  simulated meter) · `USER_ENTERED` · `ESTIMATE` · `UNKNOWN` (offline/stale) — built by `lib/agent/evidence.js`,
  never parsed from the model's text. Battery-% claims the user did not state are flagged (`claimGuard`)
  and a correction is appended: the wallbox has no vehicle link and cannot know the car's SoC.
- Tests: `test/ai_safety.test.js` (mock model; no network).

## Redeploy
1. `npm test` (pg-mem; 48 tests, mocks only).
2. Zip `package.json` (`{"type":"module"}`), `index.mjs`, `lib/core.js`, `lib/neonhttp.js`, `lib/router.js`.
3. Deploy: Neon API `POST /projects/{project}/branches/{branch}/functions/smartcharge/deployments`
   (multipart `zip`, optional `environment` JSON) or `neon functions deploy smartcharge --src index.mjs --no-bundle`.
4. Live check: `CLOUD_URL=… REGISTRATION_KEY=… node test/live_smoke.mjs` (uses WB-LIVETEST-* devices).

## Provision a wallbox (serial, USB)
1. Internet Wi-Fi: `python firmware/tools/provision_wifi.py` (password typed by the owner).
2. `cloud provision <URL> <REGISTRATION_KEY>` — the ESP32 generates its own secret and registers.
3. `cloud pair` — 8-digit code on the TFT/serial, 10 min, single use → enter in the app
   (Settings → Connection → Internet). `cloud status`, `cloud off` for diagnostics/reset.

## Security controls
SHA-256-hashed device secrets / app tokens / pairing codes; app token bound to one device
(no cross-device access); pairing brute-force limit (10 failures / 10 min / IP); allow-listed
commands; client command IDs (duplicate → 409); 15 s command expiry (device re-checks);
acknowledgements; online = synced within 25 s. The ESP32 validates every cloud command with
the same state machine as local commands — START requires the local RFID authorization (authId),
so the cloud can never energize the relay on its own. Comm loss: charging continues locally,
no automatic restart.

## Rollback
Revoke an app: `UPDATE app_tokens SET revoked = true WHERE device_id = 'WB-001'`.
Disable remote on a wallbox: serial `cloud off`. Previous function versions: redeploy an older zip.
