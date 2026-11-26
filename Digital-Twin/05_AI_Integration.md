# AI Integration — status, architecture, run instructions

Evaluated 2026-11-17. Rule applied: *evaluate before changing; no working model replaced without evidence.* No model was retrained or replaced in this run.

## 0. Compliance pass 2026-11-17
- Gemini call (cloud) bounded by a 20 s timeout in `FallbackIntentSource`; timeout or any error → offline parser answers (tests: `compliance_test` "a hanging cloud call times out …", "a throwing cloud call falls back too").
- Responses are validated (`parseIntentResponse`, slot range checks — out-of-range values rejected, not clamped).
- Capability limits answered locally, AR + EN: cannot start charging without RFID, control GPIOs, change the charger current (set by hand), read the real SoC, control the battery (`capability_limits.dart`, `final_delivery_test`).
- Parser fix: a number followed by %, kWh, kW or A ("at 10%") is no longer read as a clock time (`compliance_test`).

## 1. Inventory (exists & works / incomplete / missing)

| Component | Where | Purpose | Inputs → outputs | Data provenance | Maturity (2026-11-17) |
|---|---|---|---|---|---|
| **AI charging assistant** (Run 2) | app `lib/assistant/*`, backend `cloud/lib/assistant.js` | Natural-language goal → structured intent → Digital-Twin plan | text → `IntentResponse` (validated JSON) → `PlanResult` | user text; Gemini (backend, key never in app) | **exists & works**, but NL needed Gemini; `GEMINI_API_KEY` not set on the live function → manual form only. **Completed now:** offline parser (below) |
| **Offline goal parser** (NEW) | `lib/assistant/local_intent_source.dart` | deterministic AR (Egyptian) / EN extraction, fallback when Gemini unavailable/unpaired/offline | same `IntentResponse` contract | rules only, no data | **new, tested** (7 tests incl. the brief's example end-to-end) |
| **Edge-AI anomaly detector** v2.0.0-egypt-evonly (Run 3/4) | firmware `src/anomaly/*` (on ESP32, advisory), app `lib/edge_ai/*` (replay/telemetry view), training `edge_ai/training/*` | flag abnormal EV-line behaviour (loose contact, creep, sag …) | 1 s frames (V, I_ev, PF, contactor) → score, class, rule flags | UCI household (public) + **synthetic** EV sessions + **modeled** Egyptian load; anomalies **synthetic** | **exists & works** in SIM (C test == Python: 2845/2845 frames, 10 warnings). Never run on real data; advisory only, `ANOMALY_AUTO_PAUSE 0` |
| **Monthly consumption / tier-crossing forecast** v2 (Run 3/4/7) | `edge_ai/training/train_forecast_egypt.py`, app `lib/forecast/*`, backend `cloud/lib/forecast*.js` | Egyptian tariff tier crossing probability, 650 kWh cliff | meter readings / ≈ months → forecast + probability | UCI + Open-Meteo Cairo + one real bill (July 2026) | **exists & works**; labelled "≈ Approx." |
| **Bill calibration** (Run 7) | `edge_ai/training/bill_calibration.py` | scale modeled household to the user's bill | 1 bill → factor 0.5002 | one real bill | exists; one data point only |
| Mission control / agent diagnosis | `cloud/lib/agent/*`, `diagnosis.js` | explain telemetry, faults (now also per-channel sensor states) | telemetry → findings | REAL telemetry | exists & works; **extended** for `FLAT_AT_RAIL` / unverified voltage calibration |

## 2. Architecture
```mermaid
flowchart LR
  U["User text (AR/EN)"] --> FB["FallbackIntentSource"]
  FB -->|paired + key| G["backend /api/app/assistant (Gemini, strict JSON)"]
  FB -->|otherwise| L["LocalIntentSource (rules)"]
  G --> IR["IntentResponse (validated)"]
  L --> IR
  IR --> AC["AssistantController (goal validation, questions)"]
  AC --> PL["ChargingPlanner + Twin SessionForecast + Egyptian tariff"]
  PL --> PR["PlanResult: options, energy, cost, feasibility, reasons"]
  PR -->|approval BUTTON| SIM["VirtualWallbox (Simulator only)"]
  PR -. "never" .-x PHYS["services/esp32 · cloud · PhysicalCommandGate"]
```

## 3. Safety constraints (enforced, tested)
- AI cannot start charging, bypass RFID, or touch GPIO/relay/contactor: import-graph isolation (`assistant_isolation_test`, `sim_isolation_test`), runtime gate (`SIM_ORIGIN_REJECTED`), backend 403 for non-REAL origin (`sim_origin.test.js`), firmware START needs the local RFID `authId`.
- A chat "yes" is not an approval; execution needs the button and runs in the Simulator only.
- Synthetic / modeled data are labelled; simulated values carry `SIMULATED`, non-measured numbers "≈ Approx." / "تقريباً".
- Inference that does not fit the ESP32 (assistant, forecast, Twin) runs in the app/backend.

## 4. Run instructions
```
cd D:\app\smartcharge   (HOME=%USERPROFILE%)
D:\src\flutter\bin\flutter.bat test test\local_intent_test.dart test\assistant_controller_test.dart test\assistant_isolation_test.dart test\edge_ai_test.dart
cd D:\app\edge_ai ; python -m pytest -q tests            (EDGE_AI_SLOW=1 for full retrain reproduction)
cd D:\app\firmware\test ; bash run_all.sh                 (C anomaly detector == Python, SIM stream)
cd D:\app\cloud ; npm test                                (assistant/forecast/diagnosis, Gemini mocked)
```
Optional live Gemini: set `GEMINI_API_KEY` on the Neon function (owner; paid/billing decision) — the app then prefers it and falls back to the local parser on any failure.

## 5. Limitations
Local parser understands numbers with %, kWh/كيلوواط ساعة, A/أمبير, clock times with الصبح/بالليل/am/pm, بكرة/النهارده, and keyword intents; anything else → the controller asks. Anomaly model trained on synthetic anomalies; no real fault ever recorded. Forecast calibrated to one bill.
