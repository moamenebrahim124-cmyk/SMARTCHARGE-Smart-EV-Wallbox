# Conversational goal-based charging planner (2026-10-26)

## 1. Existing functionality (verified in code before changes)
- Authoritative calculator: `cloud/lib/twin.js` (slot simulation, NOW/WINDOW/CHEAPEST, uncertainty band, overcurrent + house-headroom violations). The app's Lab uses a Dart port verified against it by 10 shared golden vectors.
- Missions with a lifecycle and user-only approval (`missions.js`, `mission_control.js`); AI agent with a provider-neutral loop (Gemini default, Anthropic optional) and 13 validated tools.
- Data-quality labels: telemetry freshness (LIVE/STALE/OFFLINE/UNKNOWN) and provenance (REAL/UNVERIFIED/SIMULATED).
- Baseline tests: backend 49/49, Flutter 97/97.
- Missing before this work: structured goal with field sources, deterministic follow-up questions, Arabic, scenario variants (latest start, reduced target), feasibility alternatives, a plan-approval flow.

## 2. Architecture and data flow
```
User text (EN/AR) ─► POST /api/app/planner {message, goal, pendingQuestion}
   │  LLM (Gemini JSON mode) → extraction ─► strict schema check ─► every number must appear in the user's words
   │                                         (else: "please confirm") ─► range check (else: invalid, asked again)
   ▼
 structured goal (USER facts only; sent back to the client each turn)
   ▼
 resolveInputs: USER | PROFILE | MEASURED(LIVE/UNCALIBRATED/SIMULATED) | HISTORY | ASSUMED | MISSING
   ▼ missing → focused questions (deterministic, EN/AR, never repeated)
 buildPlan → lib/twin.js: NOW, LATER (your time or latest start meeting departure), WINDOW, CHEAPEST (TOU only),
             REDUCED_TARGET (highest reachable %), alternatives, recommendation objective, tariff note
   ▼
 explanation: LLM text only if every number in it appears in the computed facts; else deterministic summary
   ▼
 POST /api/app/planner/approve {goal, scenarioId} → recompute server-side → feasible only →
 existing createMission + user approve → mission ACTIVE (monitoring). No command, no START path.
```
Manual path (no AI): `POST /api/app/planner {patch}` — same validation and twin.

## 3. Files
| File | Why |
|---|---|
| `cloud/lib/planner.js` (new) | Goal schema, extraction + verification, departure resolution (ambiguity), sources, questions (EN/AR), scenarios via twin, alternatives, grounded explanation. |
| `cloud/lib/planner_service.js` (new) | `/planner` and `/planner/approve` handlers, rate limit, audit. |
| `cloud/lib/agent/gemini.js`, `anthropic.js` | `extractJson` (structured JSON output) and `generateText`. |
| `cloud/lib/agent/agent.js` | Exposes the adapter to the planner (same provider/config). |
| `cloud/lib/missions.js` | Optional `departureAtMs`, `efficiencyPct` in mission specs (backward compatible); a power the user states wins over measured. |
| `cloud/lib/mission_control.js`, `router.js` | Wiring of the two routes. |
| `cloud/test/planner.test.js` (new), `gemini_live_check.mjs` | 16 mock tests; opt-in live step for EN/AR extraction. |
| `smartcharge/lib/state/planner.dart` (new) | Planner client state (goal round-trip, questions, plan, approval, Open in Lab). |
| `smartcharge/lib/screens/twin/planner_view.dart` (new) | Chat, example prompts (EN/AR), inline answers, goal summary with source badges, scenario cards + details, alternatives, Approve plan, Revise goal, manual goal sheet. |
| `smartcharge/lib/screens/twin/twin_screen.dart` | New "Planner" segment (Lab · Planner · Missions); Lab stays the default. |
| `smartcharge/lib/core/di/app_scope.dart` | Registers `PlannerState`. |
| `smartcharge/test/planner_test.dart` (new) | 8 tests incl. 360-px overflow check. |

## 4. API
- `POST /api/app/planner` `{message? | patch?, goal?, pendingQuestion?, tzOffsetMin?}` → `{simulationOnly, goal, inputs, notes, questions, invalid, plan, explanation{text, source: AI|COMPUTED}, ai{status, code}, telemetry}`
- `POST /api/app/planner/approve` `{goal, scenarioId, tzOffsetMin?}` → `{approved, reason, mission, scenario, note}`; 409 `SCENARIO_NOT_FEASIBLE` / `INCOMPLETE_GOAL`.
- Database: **no new migration** (uses `missions`, `audit_log` from migration 002).

## 5. Environment
Unchanged: `GEMINI_API_KEY` (server only), optional `GEMINI_MODEL`, `AGENT_PROVIDER`, `AGENT_ACTIONS_MODE=simulate`. Planner AI calls are capped at 60/hour per wallbox.

## 6. Status
| Item | Status |
|---|---|
| Planner backend + app | Implemented and tested (mock model + deterministic twin). |
| Real Gemini extraction/explanation | Not verified — run `cloud\scripts\gemini-live.ps1` (now includes EN + AR planner steps). |
| Deployment | Not deployed: Neon CLI sign-in pending. Bundle ready in `.deploy/`. |
| Hardware | Not involved: planning only; approval creates a monitored mission, never a command. |
| Arabic on the web build | Hint text shows boxes (no Arabic font offline); Android uses system fonts. |
