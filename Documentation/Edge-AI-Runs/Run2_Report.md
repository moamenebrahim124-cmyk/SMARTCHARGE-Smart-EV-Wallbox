# Run 2 Report — Conversational AI and Goal-Based Charging (Virtual Execution Only)

Date: 2026-10-26 · Scope: `smartcharge/` (app) and `cloud/` (backend). Firmware **not modified** (no firmware file newer than the backup), ESP32 **not flashed**, no hardware command sent, nothing deployed.

Backup (taken before the first edit): `D:\app\_backup_pre_run2_assistant_20261026\` (`smartcharge/lib`, `smartcharge/test`, `pubspec.yaml`, `cloud/lib`, `cloud/test`, `cloud/index.mjs`, `cloud/package.json`).

## 0. Prerequisite check (Run 1)
Verified before starting: Run1_Report.md present; `lib/simulator/` (SIM/REAL boundary, `PhysicalCommandGate`), `lib/comparison/twin_sim_comparison.dart` present; `flutter analyze` clean, `flutter test` 158/158, backend `npm test` 67/67. Run 1 is complete.

## 1. Summary
| Item | Result |
|---|---|
| Flutter tests | **204 / 204 pass** (158 before + 46 new) |
| `flutter analyze` | **No issues** |
| Backend tests (`npm test`) | **78 / 78 pass** (67 before + 11 new) |
| Release APK | Built — `smartcharge/build/app/outputs/flutter-apk/app-release.apk`, 54.7 MB, SHA-256 `e0f3c8a9…4559f60e` (not installed on a phone) |
| Web build | Built (`flutter build web --release`). Browser visual check **started but not completed** (welcome screen with banner rendered; the assistant screen was not checked visually — usage limit). |
| Live Gemini | **Not called.** All model calls are mocked in tests. |
| Deployment | None. |

## 2. Audit (Phase A) — what was reused
- **AI provider abstraction**: `cloud/lib/agent/agent.js` (`createModelAdapter`) + `cloud/lib/agent/gemini.js` (official `@google/genai`, `extractJson` = JSON mode with `responseJsonSchema`, `classifyGeminiError`). Reused as-is; no second AI system.
- **Schema validator** `cloud/lib/agent/schema.js`, grounding helpers `mentioned` / `hourMentioned` / `detectLanguage` / Arabic-digit normalisation from `cloud/lib/planner.js` (`hourMentioned` was exported, otherwise unchanged).
- **Auth / audit / rate-limit pattern** of `mission_control.js` (`withApp`, `audit_log`).
- **Digital Twin**: Run 1 `twin/session_forecast.dart`, `domain/charging_math.dart`, `ElectricityTariff.sessionCost` (bill with − bill without), `domain/load_manager.dart` (firmware thresholds).
- **Simulator**: `VirtualWallboxControl`, `SimConfig`, presets, `compareTwinAndSim` + `TwinSimComparisonCard`.
- Existing cloud planner (`/api/app/planner`, power in kW, FLAT/TOU tariff, creates real missions) was **not** used for Run 2 because it plans real-world missions and supports TOU; it is left unchanged.

## 3. What the AI does vs what deterministic code does
| AI (Gemini, backend only) | Deterministic code |
|---|---|
| Turns ONE user message (English / MSA / Egyptian colloquial) into a JSON intent with the values the user wrote | Strict schema validation (backend **and** app), range checks, dropping numbers not present in the user's text, language detection |
| Nothing else. Model text is never displayed and never invokes anything | Missing-field detection and the questions (≤ 2 at a time), time resolution (AM/PM ambiguity → quick-reply choices), all energy / duration / completion / cost / feasibility / pause-risk numbers (Twin), alternatives, explanations (bilingual templates using only computed numbers), approval, Simulator execution |

## 4. Intents and schema
Intents: `set_goal`, `check_feasibility`, `compare_plans`, `estimate_cost`, `simulate_event`, `explain`, `clarify`.
Fields (all optional except `intent`, `language`): `currentSocPct`, `targetSocPct`, `batteryCapacityKwh`, `targetKwh`, `chargerSettingA`, `deadlineTime` (HH:MM), `deadlineDay` (today|tomorrow|unspecified), `deadlineAmPmAmbiguous`, `noDeadline`, `compareStartTime`, `event` (**whitelist**: telemetry_loss, stale_data, house_peak_load, low_voltage, noisy_sensors), `explainTopic`, `missing[]`.
Rules enforced: `additionalProperties: false` (any extra field → whole output rejected), types/enums/HH:MM pattern, non-whitelisted event → `EVENT_NOT_ALLOWED` (422), ranges SoC 0–100, capacity 5–200 kWh, kWh 0.1–200, charger 6–20 A; app adds target > current, deadline in the future, SoC-vs-kWh contradiction (> 10 %), later start before deadline.
Planning: grid energy = (target − current)/100 × capacity / efficiency; plan = start time + stop condition (energy reached **or** deadline) + charger setting to set **by hand**. Cost = bill(H+E) − bill(H); start time never changes it except when the start falls in a new billing month (stated). No off-peak pricing anywhere. Infeasible → alternatives: higher manual setting (20 A), lowest-reachable target, start earlier (when a later start was asked). Pause risk: minute-by-minute projection of the firmware load-manager rules over the Simulator's house profile.

## 5. Workflow / UI (Phases C–E)
Chat entry: new button in the Simulator screen header (injected callback; the Simulator screen still has no import path to the assistant). Persistent **SIMULATION MODE — NO REAL HARDWARE CONTROL** banner on the assistant and confirmation screens. Plan cards with SIMULATED / ESTIMATE / FEASIBLE badges, charger setting "by hand", all numbers, tier crossing, pause risk. Confirmation screen: all numbers, assumptions, SoC-estimate caveat, tariff caveat, **VIRTUAL EXECUTION ONLY**, explicit **Approve & run in Simulator** button. Chat "yes/ok/موافق/ابدأ…" is answered with "approval is only by the button" and never reaches the model or executes. Approval is single-use, bound to the plan's numbers (fingerprint), expires after 5 min. Execution: `VirtualWallboxControl.runScenario` at 60×, live progress + Twin-vs-Sim comparison card. Arabic turns render RTL. Fallback: when the AI is unavailable / misconfigured / not paired / output rejected → notice + manual goal form using the same validator and the same Twin.

## 6. Files
New backend: `cloud/lib/assistant.js` (endpoint `POST /api/app/assistant`, app-token auth, 60 calls/h, audited, reads no device state, writes only `audit_log`), `cloud/test/assistant.test.js`.
Modified backend: `cloud/lib/mission_control.js` (handler), `cloud/lib/router.js` (route), `cloud/lib/planner.js` (`hourMentioned` exported).
New app: `lib/assistant/{assistant_intent,goal,charging_planner,assistant_text,intent_source,sim_bridge,assistant_controller}.dart`, `lib/screens/assistant/assistant_screen.dart`; tests `test/assistant_{planner,controller,isolation,screen}_test.dart`.
Modified app: `lib/simulator/sim_config.dart` (`startDate`, `SimActionKind.stopSession`), `lib/simulator/virtual_wallbox.dart` (uses them), `lib/simulator/virtual_wallbox_service.dart` (`runScenario`), `lib/screens/simulator/simulator_screen.dart` (`onOpenAssistant`), `simulator_panel.dart` (opens assistant), `lib/core/di/app_scope.dart` (wiring).
Firmware: none. DB migrations: none.

## 7. Environment variables (names only)
No new ones. Uses existing backend `GEMINI_API_KEY`, `GEMINI_MODEL` (optional), `AGENT_PROVIDER` (optional). The key never reaches the app or firmware.

## 8. Tests (commands and actual results)
```
cd D:\app\smartcharge ; set HOME=%USERPROFILE%
D:\src\flutter\bin\flutter.bat analyze   → No issues found!
D:\src\flutter\bin\flutter.bat test      → +204: All tests passed!
cd D:\app\cloud ; npm test               → tests 78, pass 78, fail 0
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 → built 54.7 MB
flutter build web --release              → built
```
| # | Required area | Where |
|---|---|---|
| 1 | Extraction EN / MSA / Egyptian ("عايز العربية تبقى 80% قبل 7 الصبح") | backend `assistant.test.js`; app `assistant_controller_test.dart` (goal extraction group) |
| 2 | Missing SoC / capacity / deadline | both; ≤ 2 questions; bare-number answers; AM/PM quick replies |
| 3 | Out-of-range, contradictory | backend `invalid`; app planner + controller tests |
| 4 | Feasible / infeasible + alternatives | planner tests (63 % lower target, 20 A, start earlier), controller |
| 5 | Tier crossing; now vs later same day identical; month boundary | planner "cost" group, controller |
| 6 | Malformed / non-JSON / extra-field output | backend (7 cases), app (9 cases) |
| 7 | Prompt injection | backend (fence cannot be closed, extra fields rejected, ungrounded numbers dropped), app (no execution) |
| 8 | Event outside whitelist rejected | backend + app |
| 9 | Gemini unavailable / bad key / quota / network / not paired → fallback | backend + app (5 cases) + widget test |
| 10 | No execution without the button | controller + widget tests (chat yes, single-use, stale, expired) |
| 11 | Physical path rejects this workflow | `assistant_isolation_test.dart`: import graph, physical mode → `notSimulatorMode` and 0 command frames, SIM-origin rejected by the gate |
| 12 | Regression | all prior 158 Flutter + 67 backend tests pass; analyze; APK + web build |

## 9. Live Gemini
**Not exercised.** Every model call in the tests is a scripted mock (per instructions). The real Gemini path was not run; `npm run test:gemini-live` exists but was not executed. The backend change is local only — the deployed Neon function does not have `/api/app/assistant` until redeployed (needs your authorization).

## 10. Limitations / open items
- The AI path needs the app to be paired with the cloud backend; otherwise (and on the web build, whose HTTP client is a stub) the manual form is used.
- House load, month-to-date kWh, voltage and limit for planning come from the **Simulator's** configuration (simulated, labelled), not real measurements — consistent with virtual-only execution.
- Pause projection uses 1-minute steps and ignores the 60 s/120 s hold timers; the Simulator shows the exact behaviour and the comparison explains differences.
- A month-boundary later start assumes 0 kWh household use in the new month before the start (stated in the plan).
- Tariff default rates still the EgyptERA Aug 2026 values, not the spec's list (open decision from Run 1); tests use the configured tariff.
- Visual browser check of the assistant screen not completed; Android rendering not checked.
- Not done: deployment of the backend endpoint (needs authorization).
