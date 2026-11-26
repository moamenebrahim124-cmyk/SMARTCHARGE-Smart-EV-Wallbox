# Run 2 of 3 — Conversational AI and Goal-Based Charging (Virtual Execution Only)

## Role
Act as a Senior AI Engineer and Flutter/Backend Developer.

## Prerequisite
Run 1 is complete: the Simulator has a `SIM`/`REAL` isolation boundary and is connected to the Digital Twin through a comparison layer. Verify this before starting. If it is missing or broken, report it and stop.

## Objective
Add an AI charging assistant (Arabic + English) on top of the **existing** AI provider abstraction and Gemini integration. The assistant turns user goals into structured requests, the Digital Twin computes all numbers, and approved plans run **only in the virtual Simulator**.

---

## Project Facts (authoritative — do not contradict)

### Hardware
- ESP32 box switches a **Mode 2 portable EV charger** ON/OFF through a contactor. Single phase, nominal 220–230 V, 50 Hz.
- Charging current is set **manually on the portable charger** (typically 16 A, max 20 A). The box **cannot modulate current**.
- **No Control Pilot and no vehicle communication.** The box cannot read State of Charge, battery capacity, or vehicle limits.
- Sensors are not yet calibrated. REAL data is labeled UNCALIBRATED.

### Consequences for planning
- A plan consists only of: **start time**, **stop condition** (target grid kWh reached, or stop time), and the charger setting the user must set by hand.
- SoC-based goals require the user to provide **current SoC %, target SoC %, and usable battery capacity (kWh)**. Alternatively the user may give a target kWh directly.
- Grid energy needed = `(target% − current%) / 100 × capacity / efficiency`.
- The resulting SoC is an **estimate** that drifts with efficiency, taper, and temperature. Always say so.
- Suggesting a higher charger setting means asking the user to change it **manually on the charger**.

### Tariff
- Egyptian residential tariff is **tiered by monthly cumulative household kWh**. **No time-of-use pricing.**
- Default tiers (EGP/kWh — configurable): 0–50: 0.68 | 51–100: 0.8736 | 101–200: 1.064 | 201–350: 1.736 | 351–650: 2.184 | 651–1000: 2.352 | >1000: 2.89.
- Session cost = bill with session − bill without it, using month-to-date household kWh and the existing tier-application rule.
- **"Charge now vs later" on the same day has the same tariff cost.** Differences come only from tier crossing, month boundary, or house-load pauses affecting completion time. The assistant must never invent off-peak discounts.

### Assumptions (configurable, always shown)
Charger efficiency (default 0.90) · power factor (default 0.98) · nominal voltage.

---

## Phase A — Audit
Inspect the existing AI provider abstraction, Gemini client, prompts, backend endpoints, chat UI (if any), Twin Lab APIs, and Run 1's Simulator interfaces. Reuse them. Do not create a second AI system.

## Phase B — Structured Intents (strict schema)
The LLM returns **only** JSON validated against a schema. Supported intents:

| Intent | Purpose |
|---|---|
| `set_goal` | target SoC or target kWh, deadline |
| `check_feasibility` | can the goal be met? |
| `compare_plans` | e.g. start now vs start at a given time |
| `estimate_cost` | cost of a plan or energy amount |
| `simulate_event` | trigger a Simulator preset — **enum whitelist only** (telemetry_loss, stale_data, house_peak_load, low_voltage, noisy_sensors) |
| `explain` | explain a result, event, or infeasibility |
| `clarify` | ask for missing info |

Rules:
- Validate ranges (SoC 0–100, target > current, capacity 5–200 kWh, deadline in the future, charger setting ≤ 20 A).
- The backend maps each validated intent to a fixed function. AI text never invokes functions or hardware directly.
- Treat user text and model output as untrusted (prompt-injection resistant).

## Phase C — Workflow
1. User states a goal (Arabic, Egyptian colloquial, or English).
2. LLM extracts a structured request.
3. System detects missing fields → assistant asks focused questions (one or two at a time).
4. Validated inputs → Digital Twin.
5. Twin computes energy, duration, completion time, cost, feasibility, and pause risk from house load.
6. Assistant explains results using **only computed numbers**, plus assumptions and the SoC-estimate caveat.
7. If infeasible, offer alternatives: earlier start, higher manual charger setting, lower target.
8. User selects a plan.
9. Confirmation screen: all numbers, assumptions, charger setting to set manually, and the label **VIRTUAL EXECUTION ONLY**.
10. Approval is an **explicit UI button**, not a chat "yes".
11. Plan executes in the Simulator; progress is shown live and compared with the Twin's prediction.

No path from this workflow to real hardware may exist in this run.

## Phase D — Fallback
If Gemini is unavailable or misconfigured: show a clear notice and offer a manual goal form that uses the same validation and Twin logic. Existing Simulator and Twin Lab keep working.

## Phase E — UI
- Chat entry from the Simulator screen.
- Plan cards with numbers, assumptions, badges (`SIMULATED`, `ESTIMATE`).
- RTL support for Arabic.
- Keep the persistent banner: **SIMULATION MODE — NO REAL HARDWARE CONTROL**.

## Phase F — Tests (mock all LLM calls)
1. Goal extraction — English, Modern Standard Arabic, Egyptian colloquial (e.g. "عايز العربية تبقى 80% قبل 7 الصبح").
2. Missing-input handling (no SoC, no capacity, no deadline).
3. Out-of-range and contradictory values.
4. Feasible and infeasible goals with alternatives.
5. Cost: tier crossing; "now vs later" same day → identical cost.
6. Malformed / non-JSON / extra-field LLM output.
7. Prompt-injection attempts in user text.
8. `simulate_event` outside the whitelist is rejected.
9. Gemini unavailable / bad key → fallback.
10. Execution impossible without the explicit approval button.
11. Physical command path rejects anything from this workflow.
12. Regression: existing suites, static analysis, production build.

## Phase G — Report
What the AI does vs what deterministic code does · intents and schema · files changed · env vars (names only) · test commands with actual results · whether live Gemini calls were actually tested · limitations. Never expose secrets. Do not claim live AI integration unless actually exercised.

## Execution Rules
- Inspect before modifying; reuse existing AI and Twin code.
- Incremental, reversible changes; preserve settings and navigation.
- API keys only in backend environment variables — never in Flutter or firmware.
- Never execute physical hardware commands. Do not modify firmware.
- No deployment or destructive DB changes without explicit authorization.
- If blocked by credentials, finish everything locally testable with mocks and report the blocker.
- Implement, test, then report.
