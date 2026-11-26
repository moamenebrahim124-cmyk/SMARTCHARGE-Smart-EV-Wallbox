# AI Mission Control — audit and implementation plan (2026-10-24)

## 1. Audit summary (what exists today)

| Part | Stack | State |
|---|---|---|
| App `smartcharge/` | Flutter 3 (Dart), `shared_preferences`, no other deps | Working. Modes: Simulator (mock), ESP32 local (WebSocket/HTTP), Internet (cloud relay). Tabs: Dashboard, Sessions, Cost, Charger, Settings. |
| Backend `cloud/` | Node (ESM) request handlers, Neon Postgres (custom HTTP SQL client), deployed as a Neon Function | Live. Device register/sync, app pairing (one-time code → bearer token bound to one device), command queue (15 s TTL, duplicate IDs → 409, device ack). Only the **latest** telemetry frame is stored — no history. |
| Firmware `firmware/smartcharge_wallbox` | ESP32 Arduino | RFID (MFRC522) **real**; relay on GPIO12 **real** (remote START/STOP click confirmed by the user 2026-10-13); meter backend ADC (`device.source` / `hw.measurement` say REAL or SIMULATED; `hw.currentCal` REFERENCE/NOMINAL); contactor + mains **not** wired (relay contacts unconnected); house load manager reports `loadManagement.source` CT or SIMULATED. |
| Auth / safety | START needs the `authId` issued by a local RFID tap (single use, 60 s); ESP32 validates every command with its own state machine; comm loss keeps local control; no auto-restart after faults. |
| LLM provider | **None configured.** |
| Vehicle data | **None.** No control pilot / ISO 15118 → no battery SoC, capacity or range from the car. |
| Tariff | App-side only: EgyptERA tiered monthly brackets (EGP). Not time-of-use. |

Consequences for this feature:
- Battery %, range and SoC targets can only be **estimates from user-entered values** (capacity, starting %), never measurements.
- The wallbox switches on/off; it **cannot modulate current**. Plans can choose *when* to charge, not *how fast*.
- Scheduled start cannot be executed remotely: START always needs an RFID tap at the wallbox. Plans are advisory for starting; STOP/PAUSE/RESUME can be requested.

## 2. Components

Backend (`cloud/lib/`):
- `telemetry.js` — normalises the latest frame and labels every value LIVE / STALE / OFFLINE / UNKNOWN and REAL / SIMULATED / UNVERIFIED.
- `twin.js` — deterministic Digital Twin (slot simulation, strategies NOW / WINDOW / CHEAPEST(TOU only), power uncertainty band, house-load headroom only from a real CT).
- `missions.js` — mission spec validation, local-time resolution, lifecycle state machine, monitoring evaluation.
- `diagnosis.js` — deterministic fault checks → CONFIRMED_FAULT / PROBABLE_CAUSE / INSUFFICIENT_EVIDENCE / HARDWARE_INSPECTION_REQUIRED.
- `agent/tools.js`, `agent/schema.js`, `agent/agent.js` — typed, permission-classed tools; Claude tool-use loop (Anthropic SDK, server-side key); every call audited.
- `actions.js` — AI action proposals → user approval → validated command through the **existing** `commands` queue (mode `disabled` | `simulate` | `live`, default `simulate`).
- Tables: `device_profiles`, `missions`, `action_proposals`, `audit_log`, `telemetry_samples`, `device_events` (migration `migrations/002_mission_control.sql`).

App (`smartcharge/lib/`):
- Dashboard hero rebuilt after the reference (top-down car, charge indicator, metric cards, Stop Charging) — same screen, same controller.
- New "AI" tab: Mission Control (mission input, live state + freshness, mission progress, strategy comparison, tool history, approvals, diagnosis).
- Vehicle profile (capacity, starting %, km/kWh) in Settings, labelled as user-entered.

## 3. API contracts (all `Authorization: Bearer <app token>`, device scope from the token)

| Route | Purpose |
|---|---|
| `GET/POST /api/app/profile` | vehicle + tariff profile (user-entered) |
| `POST /api/app/agent` `{message, history?, tzOffsetMin}` | run the agent → `{reply, toolCalls[], proposals[], missions[]}` |
| `GET /api/app/missions`, `POST /api/app/missions` | list / create (structured, no AI) |
| `POST /api/app/missions/transition` `{id, action}` | approve / pause / resume / cancel (user) |
| `POST /api/app/simulate` | Digital Twin comparison |
| `GET /api/app/diagnosis` | deterministic diagnosis |
| `GET /api/app/actions`, `POST /api/app/actions/decide` `{proposalId, decision}` | AI action approvals |
| `GET /api/app/audit` | audit history |

## 4. Risks
- Model output is untrusted → every tool input is schema-validated server-side; physical requests only create proposals.
- Neon Function has no scheduler → monitoring runs event-driven on every device sync and app read.
- Retries/duplicates → proposal approval is idempotent (command id derived from the proposal id), optimistic version check on missions.
- Costs → per-device agent rate limit.
- SDK dependency → the Neon deploy must bundle `node_modules` (see `cloud/README.md`).

## 5. Tests
node:test + pg-mem for backend (twin, missions, diagnosis, tools, authorization, stale data, offline, duplicates, model failure with a fake client, simulation/live separation, lifecycle); Flutter tests for the new screens' data labelling; existing suites as regression.
