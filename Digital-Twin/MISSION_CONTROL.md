# AI Mission Control — architecture, tools, setup, rollback

Status date: 2026-10-25. Plan and audit: `docs/MISSION_CONTROL_PLAN.md`.

## 1. What is implemented, simulated, hardware-verified

| Capability | State |
|---|---|
| Charging screen (top-down car, charge indicator, energy, duration, range/cost cards, Stop Charging) | **Implemented**, verified in the simulator (web build, 375×812). Not yet checked on a phone. |
| Delivered energy, power, session time | From ESP32 telemetry; tagged LIVE / SIMULATED / UNVERIFIED / STALE / OFFLINE / UNKNOWN. |
| Battery %, range added, time remaining, session cost | **Estimates only** (labelled EST.), from measured energy + values the user enters (start %, capacity, km/kWh) / mission or auto-stop target / current bracket rate. Hidden when an input is missing. |
| Stop Charging button | Existing validated path (press-and-hold dialog → STOP → ESP32). Relay-level remote STOP was confirmed by the user on 2026-10-13; contactor/mains are still **not wired**. |
| Digital Twin (NOW / WINDOW / CHEAPEST) | **Implemented, simulation only**, deterministic, unit-tested. CHEAPEST only with a time-of-use tariff (the app's EgyptERA tariff is tiered, so it is reported as not applicable). |
| Missions + lifecycle + monitoring | **Implemented** in the backend; monitoring runs on every device sync (event-driven). Tested with pg-mem; **not deployed**. |
| Deterministic diagnosis | **Implemented**; software data only, never declares hardware healthy. |
| AI agent (tool use) | **Google Gemini** (`@google/genai` 2.27.0, model `gemini-3.5-flash-lite`) is the default provider. Mock tests: `test/gemini_agent.test.js`. **Real call verified 2026-10-25** with `npm run test:gemini-live` (plain call + one tool-loop run on an in-memory simulated wallbox; 0 commands queued). Anthropic remains selectable (`AGENT_PROVIDER=anthropic`, mock-tested only). |
| AI physical actions (STOP/PAUSE/RESUME) | Proposal → user approval → backend checks → existing command queue → ESP32 checks. Default `AGENT_ACTIONS_MODE=simulate`: **nothing is sent**. `live` mode is tested with mocks only, **never against hardware**. START is impossible by design (RFID). |
| ESP32 firmware | **Unchanged.** |

## 2. Architecture

```
Phone app (Flutter)                      Cloud backend (Neon Function, Node)                 ESP32
─────────────────────                    ───────────────────────────────────                 ─────
Charging screen ── local WS/HTTP or cloud relay ─────────────────────────────────────────►  state machine,
AI tab (Mission Control) ──HTTPS + app token──► router → mission_control.js                 RFID authId,
                                                 ├ telemetry.js   (freshness/provenance)    relay/contactor,
                                                 ├ twin.js        (Digital Twin)            local limits
                                                 ├ missions.js    (validate/resolve/lifecycle)
                                                 ├ diagnosis.js   (deterministic checks)
                                                 ├ agent/agent.js (tool loop) ─► agent/gemini.js ─► Gemini API
                                                 │                              (agent/anthropic.js optional)
                                                 │   └ agent/tools.js + schema.js (validated tools)
                                                 └ proposals ─(user approves)─► commands table ─(device sync)─►
device sync ─► core.deviceSync ─► onDeviceSync: telemetry_samples, device_events, mission monitoring
```

Authority layers (each can only restrict further):
1. **Model** proposes; its arguments are schema-validated, it never sees or chooses a device id.
2. **Backend** owns every decision: approval is user-only; state/freshness/fault/rate-limit checks; mode switch.
3. **ESP32** validates every command again with its own state machine; START needs the local RFID `authId`; comm loss keeps local control.

## 3. Tools

| Tool | Kind | Effect |
|---|---|---|
| get_wallbox_status, get_recent_telemetry, get_sensor_health, get_energy_history, get_tariff_configuration, get_active_missions, diagnose_fault | READ | none |
| simulate_charging_plan, compare_charging_strategies | SIMULATE | none (results SIMULATED) |
| create_charging_mission, pause_authorized_mission, resume_authorized_mission | MISSION | mission records only (never charging) |
| request_contactor_state_change | PHYSICAL_REQUEST | creates a proposal; START → rejected `START_REQUIRES_LOCAL_RFID` |

All tools: input schema in `cloud/lib/agent/tools.js`, validated by `schema.js`; auth = app token → device scope; every call (ok / rejected / failed) written to `audit_log`. Invalid input → `INVALID_INPUT` tool error back to the model, nothing runs.

Mission lifecycle: `DRAFT → VALIDATED → SIMULATED → AWAITING_APPROVAL → ACTIVE → COMPLETED | PAUSED | FAILED | NEEDS_INTERVENTION`, plus `CANCELLED`. Monitoring: target reached → COMPLETED; deadline passed → FAILED; telemetry older than 120 s / offline, faults, grid loss → NEEDS_INTERVENTION; no deadline → FAILED after 48 h. One ACTIVE mission per device; optimistic version check against races; duplicate specs within 10 min return the existing mission.

## 4. API (all `Authorization: Bearer <app token>`)

`GET /api/app/mc/overview`, `GET|POST /api/app/profile`, `POST /api/app/agent`, `POST /api/app/planner`, `POST /api/app/planner/approve` (see `docs/CHARGING_PLANNER.md`), `GET|POST /api/app/missions`, `POST /api/app/missions/transition`, `POST /api/app/simulate`, `GET /api/app/diagnosis`, `GET /api/app/actions`, `POST /api/app/actions/decide`, `GET /api/app/audit`. Existing routes are unchanged.

## 5. Environment (`cloud/.env.example`) and the Gemini key

| Variable | Meaning |
|---|---|
| `GEMINI_API_KEY` | **Secret.** Server-side only (Neon Function env var). Empty → AI agent disabled; missions, simulation and diagnosis still work. |
| `GEMINI_MODEL` | Default `gemini-3.5-flash-lite` (newest stable Flash-Lite in this project's `models.list`, 2026-10-25). Alternatives seen in the list: `gemini-3.1-flash-lite`, `gemini-2.5-flash-lite`. |
| `AGENT_PROVIDER` | `gemini` / `anthropic`; empty → `gemini` when `GEMINI_API_KEY` is set. |
| `AGENT_ACTIONS_MODE` | `disabled` / `simulate` (default) / `live`. Keep `simulate`. |
| `AGENT_MAX_RUNS_PER_HOUR` | Per-wallbox agent runs per hour (default 30). |

How the key is protected: read only from `process.env.GEMINI_API_KEY` in `lib/agent/agent.js`; never sent to the app, never in responses or the audit log (asserted by a test); errors are reduced to reason codes. The Flutter app/APK contains no key.

Configure it (no secret in files): in the Neon console, function `smartcharge` → environment variables → add `GEMINI_API_KEY`; or pass it in the deployment's `environment` JSON. Locally: `GEMINI_API_KEY=… npm run test:gemini-live` in your own terminal (or a git-ignored `.env`).

Gemini call handling (`lib/agent/gemini.js`): 30 s timeout, 1 SDK retry, SDK automatic function calling disabled (the backend runs tools after validation), function results returned with the call id, model content echoed back unchanged (thought signatures). Error codes returned to the app: `MODEL_QUOTA_EXHAUSTED` (daily/zero quota), `MODEL_RATE_LIMITED` (per-minute), `MODEL_AUTH_FAILED`, `MODEL_BAD_REQUEST`, `MODEL_NOT_FOUND`, `MODEL_TIMEOUT`, `MODEL_UNREACHABLE`, `MODEL_PROVIDER_ERROR`, `MODEL_REFUSED` (safety block), `MODEL_INVALID_OUTPUT` (malformed function call after one retry, empty candidates), `MODEL_MAX_TOKENS`. Loop limits: 8 iterations, 75 s per run.

Quota and cost: each agent question uses 2–6 model calls (one per tool round), each sending the system prompt plus 13 tool declarations (a few thousand input tokens). The live check used 6 input / 1 output token for the plain call. Free-tier and paid limits and prices are set per project by Google and change; **check them in Google AI Studio (Usage / Rate limits) for this key** — they could not be read from Google's docs from this machine. `AGENT_MAX_RUNS_PER_HOUR` caps usage per wallbox; quota exhaustion is reported to the user and executes nothing.

## 6. Local setup and tests

```bash
cd cloud && npm install && npm test          # 65 mock tests (relay, Mission Control, Gemini mock, twin vectors, planner) — no network
GEMINI_API_KEY=... npm run test:gemini-live  # REAL model check (opt-in, costs quota; in-memory DB, cannot reach a wallbox)
cd smartcharge && flutter analyze && flutter test   # 69 tests (58 existing + 11 new)
```
Web preview of the app in simulator mode: `flutter build web --no-web-resources-cdn`, then serve `smartcharge/build/web` (see `.claude/launch.json`). Mission Control needs the Android/desktop build (the web build has no cloud HTTP client) and Internet pairing.

## 7. Deployment (NOT done — needs your approval)

1. Apply `cloud/migrations/002_mission_control.sql` to the Neon branch (additive; no existing table changes).
2. The backend now depends on `@google/genai` (and `@anthropic-ai/sdk`): deploy with bundling (`neon functions deploy smartcharge --src index.mjs` *without* `--no-bundle`, or bundle with esbuild first). The old zip recipe (no node_modules) will fail at import.
3. Set function env: `GEMINI_API_KEY` (secret), optionally `GEMINI_MODEL`, and `AGENT_ACTIONS_MODE=simulate` (keep until a supervised hardware test of `live`).
4. Run `npm test`, then `test/live_smoke.mjs` against the deployment.
5. Install the 1.3.0 APK.

## 8. Rollback

- Backend code: redeploy the previous zip (`cloud/function.zip`) or restore `_backup_pre_mission_control_20261024/cloud`.
- Database: `cloud/migrations/002_mission_control.down.sql` drops only the new tables.
- Disable AI actions instantly: `AGENT_ACTIONS_MODE=disabled`; disable the agent: unset `GEMINI_API_KEY`; switch model: `GEMINI_MODEL`.
- App: reinstall `SmartCharge-1.2.0.apk`, or restore `_backup_pre_mission_control_20261024/smartcharge`.

## 9. Known limitations
- Only one real Gemini agent run so far (a status question, one read-only tool). Mission creation, simulation and proposals have been exercised with the mock model only; answer quality is not yet measured.
- No hardware test of AI-approved commands (`live` mode).
- Monitoring only runs when the device syncs or the app reads; a wallbox that stops syncing is detected on the next app read.
- The app's tariff is tiered by monthly consumption; the backend receives the current bracket's marginal rate as a flat price (labelled), so cost figures are estimates.
- Battery % depends on the user typing the start % for each session.
