# Digital Twin Guide — decision support (دليل التوأم الرقمي)

Status 2026-11-17: **exists & works** (Runs 1–2, Twin engine shared bit-exact with the backend via golden vectors) and **completed** with offline natural-language goals (`lib/assistant/local_intent_source.dart`).

## What it does
Goal in words → structured parameters → plans with start/finish, energy, cost, feasibility, reasons and alternatives. What-if scenarios run on the virtual wallbox only. **No physical effect.**

| Input | Source |
|---|---|
| Current SoC %, target SoC % (or kWh to add) | user (the box cannot read SoC) |
| Battery capacity kWh | user |
| Charger current | setting on the portable charger (6–20 A; **design limit 20 A single-phase**) |
| Ready-by time | user ("الساعة 7 الصبح", "by 7:30 pm", "بكرة") |
| Tariff | Egyptian residential, versioned with effective date (`models/tariff_versions.dart`; pre-Aug-2026 table reproduces the July 2026 bill; post-Aug table ≈) |
| House load (what-if) | simulated profiles only (no house sensor) |

Outputs (`PlanResult`): required grid energy (efficiency assumed and shown), options NOW / LATER / cheapest window, start and finish times, cost in EGP per tier, feasible / partially feasible (with the reachable SoC), notes with reasons (deadline too close, tier crossing, undervoltage pauses, load-management pauses in SIM), approximate labels.

## Example
"عايز العربية تكون جاهزة الساعة 7 الصبح" → deadline 07:00 (next day if past) → assistant asks for current SoC and capacity → "البطارية 35% وعايز 80% والسعة 50 كيلوواط ساعة" → plan with start options, energy (≈ 0.45 × 50 ÷ 0.9 assumed efficiency ≈ 25 kWh from the grid), duration at the set current, ≈ EGP cost and feasibility. The parse → questions → plan path (with zero executions) is tested in `test/local_intent_test.dart`; the plan numbers themselves are covered by the existing planner/Twin suites.

## How to use (app)
Assistant tab → type the goal (Arabic or English) → answer questions → review plan → "Review & approve" runs it **in the Simulator** only. Twin tab → What-If Lab for manual scenarios.

## Explicit limits
- No real SoC, no current control, no IEC 61851 Control Pilot: the box switches the outlet **on/off only**.
- Plans are estimates (≈); charger efficiency and taper are assumptions.
- AI recommends timing only; **RFID remains mandatory** for any real session; the assistant cannot start one.
