# Run 4 — Egypt Localization and Calibration

## Role
Act as a Senior Energy Data Engineer, Embedded ML Engineer, and Flutter/Backend Developer.

## Prerequisite
Runs 1–3 are complete. Read `D:\app\Edge AI\Run1_Report.md`, `Run2_Report.md` (if present), and `Run3_Report.md` first and verify the Simulator, tariff module, anomaly pipeline, and forecast exist. If anything is missing, report and stop.

## Hardware Correction (CONFIRMED by the user — overrides Runs 1–3)
- The box has **only ONE current sensor**: **SCT-013-100, "100A/1V"** (voltage output, internal burden) on the **EV charging line** (GPIO34). 
- **There is NO house-main current sensor.** GPIO36 is unused. Any earlier mention of a house SCT is wrong.
- Consequences — implement all of them and report every change:
  1. `Irms_house` / house power exist **only in `SIM`**. In `REAL` mode they are absent — never fabricate them.
  2. **Load management** (house + EV > limit) cannot run on real data. In `REAL` mode disable it or switch to a user-entered fixed house-load estimate clearly labeled `ESTIMATE — NOT MEASURED`. Keep it fully working in `SIM`.
  3. **Month-to-date household kWh** in `REAL` mode comes from **user input** (meter reading or prepaid-meter app) plus EV kWh measured by the box. Add an input for periodic meter readings.
  4. Anomaly detector: provide an **EV-only feature set** for `REAL` (no house features). Train/evaluate that variant, export it as the default firmware model, and report its metrics vs the Run 3 model. House-related classes (`over_limit`) become `SIM`-only.
  5. Remove GPIO36 sensor reads from firmware (or leave as disabled/optional config); free ADC time accordingly.
  6. Fix all docs, UI labels, and reports that claim a house sensor.

## Objective
Make every model, default, simulation, and calculation reflect **a real Egyptian household** as closely as possible: current tariff and billing rules, Egyptian grid behavior, Egyptian household load (air conditioning, water heater, evening peak, weekend, Ramadan), Cairo weather, and — most importantly — **the user's own electricity bills** as ground truth.

All Run 1–3 safety rules still apply: Simulator isolation, advisory-only detector, no flashing, no hardware commands, no deployment without authorization.

---

## Inputs from the user (file: `D:\app\edge_ai\config\egypt_household_profile.json`)
Create this file with a documented template if it does not exist. The user fills it; work with clearly labeled defaults until then.

```json
{
  "city": "Cairo",
  "latitude": 30.04, "longitude": 31.24,
  "meter_type": "prepaid | postpaid | coded",
  "monthly_bills": [ { "month": "YYYY-MM", "kwh": null, "amount_egp": null } ],
  "customer_service_fee_egp": null,
  "residents": null,
  "air_conditioners": [ { "hp": 1.5, "inverter": false } ],
  "electric_water_heater": { "present": true, "kw": 1.5 },
  "other_large_loads": [],
  "ev": { "usable_battery_kwh": null, "charger_setting_a": 16 }
}
```

Rules: never invent the user's bills, appliances, or battery capacity. Missing values → defaults labeled `DEFAULT — NOT USER DATA`.

---

## Phase A — Tariff (Egypt, versioned)

### A1. Current residential prices (EGP/kWh)
Reported in Egyptian press after the 2026 increase (verify against the official EgyptERA / Ministry of Electricity table or the user's bill before finalizing):

| Segment | kWh band | Price |
|---|---|---|
| Up to 100 kWh/month | 0–50 | 0.68 |
| | 51–100 | 0.87 |
| 101–650 kWh/month | 0–200 | 1.00 |
| | 201–350 | 1.73 |
| | 351–650 | 2.18 |
| 651–1000 kWh/month | 0–1000 (all consumption) | 2.35 |
| Above 1000 kWh/month | all consumption | 2.89 |

### A2. Billing rule
- Implement the **Egyptian segmented rule** as the default: the segment is chosen by the month's total consumption, and higher segments lose the cheaper lower bands (e.g. above 650 kWh all kWh are billed at the 651–1000 price; above 1000 all at the top price).
- Keep the current Run 1 rule available as an alternative; make the rule a setting.
- Add the monthly **customer service fee** (configurable, from the user's bill).
- Coded-meter pricing: configurable flat rate, used only if `meter_type = coded`.
- Store tariffs as **versioned tables with effective dates** and a source field. Bills are computed with the tariff valid in that month.

### A3. EV cost and the "cliff"
- Session cost = bill with session − bill without it (unchanged), now using the segmented rule.
- Detect and show **segment cliffs**: e.g. crossing 650 kWh re-prices *all* household kWh, so one EV session can raise the bill far more than its own kWh × price. Show this explicitly in the app and in the Twin.
- Advise only on *how much* to charge this month (to stay under a boundary), never on time of day — there is no time-of-use pricing.

### A4. Validation against real bills
If `monthly_bills` are provided: recompute each month's bill from its kWh and compare to `amount_egp`. Report the error per month. If errors are large, flag the tariff or rule as unverified instead of tuning numbers silently.

## Phase B — Cairo Weather
- Use the **Open-Meteo** historical archive and forecast APIs (free, no API key) for the configured coordinates: hourly 2 m temperature for the past years and the next 16 days.
- Cache raw responses in `data/raw/open_meteo/` with provenance metadata.
- Derive cooling degree hours (base temperature configurable, default 24 °C).
- Timestamps in **`Africa/Cairo` via the IANA tz database** (Egypt observes DST — never hard-code a UTC offset).

## Phase C — Egyptian Household Load Model
No public minute-level Egyptian household dataset is assumed. Build an **Egypt-adapted load model** and document every assumption:

1. **Base shape** from UCI (Run 3), with appliance components re-weighted.
2. **Air conditioning** driven by Cairo hourly temperature × number and HP of ACs (inverter vs non-inverter duty cycle), concentrated in afternoon and night.
3. **Electric water heater** cycles.
4. **Daily pattern:** evening peak roughly 19:00–00:00, late nights.
5. **Weekend = Friday and Saturday.**
6. **Ramadan:** shift the evening peak around iftar (sunset) and add suhoor activity. Compute Ramadan dates and sunset times from a calendar/astronomy library, not hard-coded.
7. **Seasonality:** summer (roughly June–September) AC dominance.
8. **Calibration to the user's bills:** scale the components so simulated monthly kWh matches each bill month. Report the fit error. Without bills, label the profile `UNCALIBRATED — DEFAULT EGYPTIAN PROFILE`.

The result replaces the house-load source in the Simulator (selectable: `UCI (Paris)` vs `Egypt model`) and feeds the forecast.

## Phase D — Egyptian Grid Behavior (Simulator)
Add or update presets, all `SIMULATED`:
- Nominal 220 V, 50 Hz. Normal range including **summer evening sag** (~200–210 V) under heavy load.
- **Brownout** near 190 V → VA-Protector undervoltage trip behavior (simulate the protector cutting supply; software only observes).
- **Power outage** (scheduled or unscheduled, e.g. 1–2 h) and **restore**: verify the existing firmware/app behavior after power returns. Do not change the resume policy; report what it currently does and whether it is safe (a session must not silently resume without the policy the project already defines).
- **Voltage surge / transient** on restore.

## Phase E — Retrain on Egyptian Conditions
1. **Anomaly detector:** add Egyptian normal conditions (evening sag, summer AC load, Ramadan profile) to the `normal` class so they are **not** flagged. Re-run the Run 3 evaluation; report false-alarm rate before vs after on the Egyptian test set. Re-export the model and rebuild firmware (compile only).
2. **Monthly forecast:** add features — Cairo temperature / cooling degree days, weekend days, Ramadan days, month. Compare against linear extrapolation (the Run 3 baseline). Evaluate on held-out data **and** on the user's bills if provided. Ship the better one; if neither beats the baseline, ship the baseline and say so.
3. Output **segment-crossing probability** for the month, not only a point estimate.

## Phase F — App Localization
- Arabic as default language with full RTL; English selectable.
- Currency EGP (ج.م), Egyptian number/date formats, `Africa/Cairo` time.
- Household profile screen to fill `egypt_household_profile.json` (bills, ACs, heater, battery capacity) with validation.
- Bill-check screen: computed vs actual bill per month.
- Cliff warning card: "شحنة النهاردة هتعدّي 650 ك.و.س وتزوّد الفاتورة X ج.م".
- Label everything: `SIMULATED`, `ESTIMATE`, `DEFAULT — NOT USER DATA`, `UNCALIBRATED`.

## Phase G — Tests
1. Segmented tariff: every boundary (50, 100, 200, 350, 650, 1000) ±1 kWh; cliff cases; service fee; versioned tariff selection by month.
2. Bill validation against sample bills.
3. Open-Meteo client with recorded fixtures (no live calls in tests); tz/DST correctness.
4. Load model: AC response to temperature; Friday/Saturday weekend; Ramadan shift; monthly calibration fit.
5. Grid presets: sag, brownout trip, outage/restore, surge — and Simulator isolation still holds.
6. Anomaly false-alarm rate on Egyptian normal data ≤ Run 3 limit; detection rates not degraded beyond a documented tolerance.
7. Forecast vs baseline metrics reproducible from seed.
8. Arabic/RTL widget tests.
9. Regression: firmware native tests, Python, backend, Flutter, static analysis, release builds.

## Phase H — Report (`D:\app\Edge AI\Run4_Report.md`)
Tariff table used and its source/verification status · bill validation results · load model assumptions and calibration fit · weather data provenance · anomaly and forecast metrics before vs after · outage/restore behavior found · files changed · tests with actual results · limitations.

Mandatory statements:
- Egyptian household behavior is **modeled**, calibrated to the user's bills where provided — not measured by this project's sensors.
- Tariff prices must be re-verified whenever the government changes them.

## Execution Rules
- Back up every file before changing it (`_backup_pre_run4_egypt_<date>\`).
- Reuse the existing tariff, Simulator, Twin, and Run 3 pipeline; do not rebuild them.
- Never invent user data, prices, or battery capacities; label defaults.
- Never flash the ESP32 or send hardware commands. Compile only.
- No deployment or destructive DB changes without explicit authorization.
- If blocked, finish everything locally testable and report the blocker.
- Implement, test, then report.
