# Run 1 of 3 — Simulator Upgrade, Hardware Isolation, Digital Twin Integration

## Role
Act as a Senior Embedded Systems Engineer, IoT Architect, and Flutter/Backend Developer.

## Objective
Upgrade the existing in-app Simulator of my ESP32 EV Wallbox project into a configurable virtual wallbox, guarantee it can never control real hardware, and connect it to the existing Digital Twin / Twin Lab so predicted and simulated behavior can be compared.

This run does NOT include the AI chat (Run 2) or anomaly detection / Edge AI (Run 3). Design interfaces so those runs can plug in later.

---

## Project Facts (authoritative — do not contradict)

### Hardware
- Controller: ESP32 DevKit (ESP-WROOM-32): ~520 KB SRAM, 4 MB flash, dual core, no AI acceleration.
- Supply: single phase, nominal 220–230 V, 50 Hz (Egypt).
- The box switches power to a **Mode 2 portable EV charger** through a 2-pole contactor driven by a relay on GPIO12 (HIGH = ON). Output is an IEC 60309 blue 32 A socket, so the box is connector-agnostic.
- Charging current is set **manually on the portable charger** (typically 16 A, design max 20 A). The box can only switch charging **ON or OFF**. It cannot modulate current.
- **No Control Pilot and no vehicle communication.** The box cannot read State of Charge, battery capacity, or vehicle limits. These exist only if the user enters them.
- Sensors (ADC1): ~~SCT-013-050 EV current → GPIO34; ZMPT101B voltage → GPIO35; SCT-013-100 house main current → GPIO36.~~ **[Corrected 2026-11-17 (F10): the fitted EV sensor is SCT-013-100 "100A/1V" (100 A/V, internal burden) on GPIO34; there is NO house current sensor — GPIO36 is unused. See handoff.md §3a.]**
- **Sensors are not yet working/calibrated.** Any data from the REAL source must be labeled UNCALIBRATED until a calibration record exists.
- Hardware protection (MCB C25, RCCB 30 mA Type A, VA-Protector OC 22 A / OV 250 V / UV 190 V, emergency stop) is independent of software. No software feature may replace, bypass, or weaken it, or the existing firmware safety state machine.

### Tariff
- Egyptian residential electricity is **tiered by cumulative household kWh per billing month**. There is **no time-of-use pricing**.
- Default tiers (EGP/kWh — verify before use, keep configurable): 0–50: 0.68 | 51–100: 0.8736 | 101–200: 1.064 | 201–350: 1.736 | 351–650: 2.184 | 651–1000: 2.352 | >1000: 2.89.
- How tiers are applied (marginal per bracket vs. whole consumption at the reached tier) must be a configurable rule. Reuse the existing implementation's rule; do not silently introduce a new one.
- **Cost of an EV session** = monthly household bill with the session − bill without it, given month-to-date household kWh. Starting earlier or later on the same day does not change cost; only the monthly total (and crossing a tier) does.

### Modeling assumptions (configurable, always shown to the user as assumptions)
- Power factor for simulated telemetry (default 0.98).
- Charger efficiency grid → battery (default 0.90).
- Optional end-of-charge taper — simulation only, labeled approximate.

### Data labels (use consistently everywhere)
`LIVE` · `SIMULATED` · `UNCALIBRATED` · `STALE` · `OFFLINE`

---

## Phase A — Audit (do first, then continue without stopping)
Inspect and run tests for:
- Existing Simulator, telemetry models, firmware ↔ backend ↔ app protocol.
- Backend APIs and database schema.
- Digital Twin / Twin Lab and their calculation code.
- Flutter navigation, state management, settings.
- Every code path that can reach the relay/contactor, and existing safety interlocks.
- Tariff and load-management logic (pause/resume with hysteresis when house + EV exceeds a limit).

Write a short internal plan, then implement.

## Phase B — Isolation Boundary (before any new controls)
- Introduce or reuse a single `DataSource` concept: `SIM` | `REAL`. Every telemetry record and every command carries its origin.
- Virtual commands are handled only by the virtual wallbox. The physical command path must **reject** any command whose origin is `SIM`, and must log the rejection.
- The Simulator must have no import/dependency path to the physical command client. Enforce this structurally (separate module/service), not only with an `if`.
- If the current architecture cannot guarantee isolation, fix that first and report what was changed.

## Phase C — Virtual Wallbox
### States
Map onto the project's existing state model (do not create a conflicting one). Needed coverage: OFFLINE, IDLE, RFID_AUTHENTICATION, READY, CHARGING, PAUSED, COMPLETED, FAULT.

### Telemetry (all labeled SIMULATED)
- Voltage, EV current, house current, active power `P = V × I × PF`, energy (time integration), session duration, month-to-date household kWh, session cost via the tariff rule above.
- Simulated house load profile so load management and tier cost can be exercised.
- "Charger setting" (16 A / 20 A / custom ≤ 20 A) is presented as **the portable charger's manual setting**, never as a command from the box.

### Scenario controls
Start/stop · pause/resume (contactor off/on) · charger setting · voltage override · sensor noise and drift · connection loss · stale telemetry · over-limit (house + EV > limit → existing load-management pause/resume) · abnormal state transitions · **time acceleration (1×, 10×, 60×)** · reset.

### Presets
Normal 16 A session · Normal 20 A session · Low evening voltage (~195 V) · House peak load triggers pause · Telemetry loss · Stale data · Noisy sensors.

### Relay / contactor display
Show three separate values: **Requested (virtual)**, **Simulated contactor state**, **Physical state** (from real telemetry if online, otherwise "unknown — not controlled by Simulator").

### Banner
Persistent, unmistakable: **SIMULATION MODE — NO REAL HARDWARE CONTROL**

## Phase D — Digital Twin Integration
- Responsibilities:
  - **Digital Twin** = prediction engine: inputs → expected trajectory (power, energy, duration, completion time, cost).
  - **Simulator** = telemetry generator: produces readings with noise, events, pauses.
  - A **comparison layer** reads both. The Simulator must not call the Twin to generate readings, and the Twin must not read Simulator internals. No circular dependencies.
- Shared deterministic math (energy, cost, duration) lives in one domain module used by both. No calculations in UI widgets.
- Compare: expected vs simulated power, energy, duration, completion time, cost.
- **Explain deviations** using the Simulator event log (e.g. "+12 min: paused by house load limit", "−3% energy: voltage sag 200 V").

## Phase E — Tests
1. State transitions (valid and rejected).
2. Telemetry consistency (`P ≈ V·I·PF`, energy integration accuracy, time acceleration correctness).
3. Start / pause / stop / reset.
4. Tariff cost incl. tier crossing and both tier-application rules.
5. Load-management pause/resume with hysteresis.
6. Telemetry loss and stale data labeling.
7. Twin ↔ Simulator comparison and deviation explanations.
8. **Isolation proof:** automated tests showing Simulator actions cannot reach GPIO, relay, contactor, or physical charging commands, and that `SIM`-origin commands are rejected by the physical path.
9. Regression: existing backend and Flutter suites, static analysis, production build.

## Phase F — Report
Original Simulator capabilities · what was added · isolation design · Twin vs Simulator responsibilities · files changed · migrations · env vars · test commands with actual results · build status · limitations · what needs validation on the physical ESP32. Do not claim anything not actually performed.

## Execution Rules
- Inspect before modifying. Reuse existing code; do not rebuild working parts.
- Incremental, reversible changes. Preserve navigation, settings, backward compatibility. Redesign only the Simulator screen.
- Never execute physical hardware commands. Never flash the ESP32. Do not modify firmware in this run unless strictly required for the `DataSource` origin field — report it if so.
- No deployment or destructive DB changes without explicit authorization. Additive local migrations are allowed.
- Secrets only in backend environment variables.
- If blocked, finish everything locally testable and report the blocker.
- Implement, test, then report. Do not stop after the plan.
