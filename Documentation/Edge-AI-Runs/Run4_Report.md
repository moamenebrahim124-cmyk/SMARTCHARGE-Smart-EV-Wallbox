# Run 4 Report — Egypt Localization and Calibration

Date: 2026-10-27 · Scope: `edge_ai/`, `firmware/` (compile only), `smartcharge/` (app), docs.
**ESP32 not flashed, no hardware command sent, nothing deployed, no database change.**

Backup (taken before the first edit): `D:\app\_backup_pre_run4_egypt_20261027\` — firmware `smartcharge_wallbox.ino`, `src/`, `test/`, `docs/`, README; app `lib/`, `test/`, `pubspec.yaml/.lock`, `assets/`, `docs/`; backend `lib/`, `test/`, `index.mjs`, `package.json`, `schema.sql`; `edge_ai/` training, tests, models, reports, docs; `docs/`, `handoff.md` (315 files).

## Mandatory statements
- **Egyptian household behaviour is modeled**, calibrated to the user's bills where provided — **not measured by this project's sensors**. No bills were provided, so every Egyptian profile in this run is labeled **`UNCALIBRATED — DEFAULT EGYPTIAN PROFILE`**.
- **Tariff prices must be re-verified whenever the government changes them.** In this run three different 2026 tables were found; none could be checked against an official EgyptERA document (§2).

## 0. Prerequisites
Run 1–3 reports read; verified on disk: Simulator (`lib/simulator/`), tariff module (`models/tariff.dart`), anomaly pipeline (`edge_ai/training`, firmware `src/anomaly/`), forecast (`lib/forecast/`, `cloud/lib/forecast.js`). Suites green before edits.

## 1. Summary
| Item | Result |
|---|---|
| Hardware correction (one EV sensor, no house CT) | Implemented in firmware, anomaly model, app, docs (§3) |
| Tariff | Versioned tables with effective dates + source + verification status; segmented rule = default; service fee; coded meter (§2) |
| Bill validation | Implemented + tested; **no user bills provided → not run on real bills** |
| Weather | Open-Meteo ERA5 archive cached for Cairo 2021–2025 and Paris 2006–2010; **16-day forecast API not reachable** from this PC (connect timeout) (§5) |
| Egypt load model | Built, UNCALIBRATED (no bills); default ≈ 250 kWh/month winter, ≈ 690 summer (§4) |
| Anomaly (EV-only v2) | Egyptian test: false alarms **25.6 → 0.34 / 10 h**; UCI test 0.43 → 0.00; detection within tolerance; **early creep warning lost** (§6) |
| Forecast | Weather model did **not** beat linear extrapolation on real data → **baseline shipped**, with segment-crossing probabilities (§7) |
| Firmware | Compiles (`min_spiffs`): flash 1,355,171 B (68 %), static RAM 91,504 B |
| Tests | Python 62 passed + 1 slow skipped · native C++ anomaly 51/51, load manager 20, relay 69, power calc 4 · backend 83/83 · Flutter **244/244** · analyze clean |

## 2. Tariff (Phase A)
### Tables used (versioned, `lib/models/tariff_versions.dart`)
| ID | Effective | Rates EGP/kWh (0–50 / 51–100 / 0–200 / 201–350 / 351–650 / 651–1000 all / >1000 all) | Coded | Source | Status |
|---|---|---|---|---|---|
| `EG-RES-2026-04-PRESS` | 2026-04-01 … 2026-07-31 | 0.68 / 0.78 / 0.95 / 1.55 / 1.95 / 2.10 / 2.58 | 2.74 | Youm7 (2026-04-04), Ahram Business — press | PRESS-REPORTED — NOT VERIFIED |
| `EG-RES-2026-08-EGYPTERA` (default from Aug 2026) | 2026-08-01 … | 0.68 / 0.98 / 1.15 / 1.73 / 2.14 / 2.41 / 2.74 | not published → user enters | App's existing table (handoff §8b: reproduced the regulator's 8 sample bills ±1 EGP in an earlier session; **not re-checked in Run 4**) | VERIFIED AGAINST SAMPLE BILLS (earlier) |
| `EG-RES-2026-BRIEF-UNVERIFIED` | none | 0.68 / 0.87 / 1.00 / 1.73 / 2.18 / 2.35 / 2.89 | — | Run 4 brief table | **UNVERIFIED — CONFLICTS**; never auto-selected, selectable by hand |

A web search this run did **not** find the brief's 2.35 EGP rate for 651–1000 kWh; press reports give 2.10 for April 2026. **Decision needed from you:** confirm the table with your own bill (Bill check screen) or the official EgyptERA page.

### Billing rule
The app's existing `EGYPT_BANDS` rule already is the segmented rule: ≤ 100 kWh progressive over the protected bands; 101–650 kWh progressive **from 0 kWh** (protected bands lost); 651–1000 kWh the **whole month** at the 6th price; > 1000 kWh the whole month at the top price. It stays the default; `MARGINAL` and `WHOLE_AT_REACHED` remain selectable. Added: monthly customer-service fee (from the profile), coded-meter flat rate (`meter_type = coded`), bills computed with the table valid in the billed month (`BillCalculator`).

### EV cost and cliffs
Session cost = bill(H+E) − bill(H) (unchanged). New `CliffAnalysis`: boundaries crossed, apparent cost (E × current price), cliff extra from re-pricing, kWh left before the next boundary. Example (brief table): 640 kWh + 20 kWh session → bill +≈ 750 EGP, although 20 kWh × 2.18 = 43.6 EGP. Shown as a **Cliff card** in the Cost tab (Arabic: «شحنة النهاردة هتعدّي ٦٥٠ ك.و.س وتزوّد الفاتورة … ج.م») and the advice is only **how much** to charge (no time-of-use pricing). The Twin's existing cost path (`sessionCost`, tiers crossed) already uses the same tariff object; a separate Twin cliff widget was **not** added.

### Bill validation (A4)
`BillCheck` recomputes each bill month and compares with the amount; tolerance max(2 EGP, 2 %). Any month outside → banner "tariff/rule UNVERIFIED"; numbers are never tuned. **No bills in `edge_ai/config/egypt_household_profile.json` → no real validation performed.**

## 3. Hardware correction (one sensor: SCT-013-100 "100A/1V", EV line, GPIO34)
| # | Change |
|---|---|
| 1 | Firmware `HOUSE_CT_INSTALLED 0` (config.h): no house sensor object, **GPIO36 never read**; house current/power stay NaN (never fabricated); 800-sample house buffer freed (static RAM −1,664 B). |
| 2 | Load management in REAL: **disabled**. `WallboxController::lmEnforced()` = false without house CT unless the simulated reading (`house sim <A>`) is active → no `HOUSE_CT_UNAVAILABLE` block on START, no pause. Telemetry `loadManagement.state = "DISABLED"`, `source = "NONE"`; TFT line "EV sensor only - no house CT"; serial `[house] … src=NONE (not installed)`. SIM keeps the full load manager (app Simulator + `house sim`). The optional "user-entered house estimate" alternative was **not** implemented (disable chosen). |
| 3 | REAL household kWh: from **user meter readings** (Household profile) − EV kWh recorded by the box (`MeterMonthToDate`), else the monthly estimate (labeled). Cost tab states which source is used. |
| 4 | Anomaly: EV-only feature set for REAL (`house_rules=False`; ML features were already EV/voltage only). `over_limit` is SIM-only. Fixed a latent bug: the stale check compared NaN house values (never equal) → a frozen EV stream could not be detected without a house CT; NaN now compares equal (C and Python). Model v2 = new firmware default (§6). |
| 5 | GPIO36 reads removed (default build); ADC time per sample reduced to V + I_ev. |
| 6 | Docs/labels fixed: `config.h`, sketch banner, `edge_ai/FEATURES.md`, `CALIBRATION_AND_RETRAINING.md`, `firmware/docs/DEMO_GUIDE.md`, `wallbox_status.dart` doc, app dashboard LM row ("Load management disabled: the box has no house sensor"). Not changed: Run 1–3 reports (historical), `handoff.md` (historical). `firmware/docs/HARDWARE_INTEGRATION.md` §2 generic SCT-013 text left for Run 5 (sensor documentation task). |

## 4. Egypt household load model (Phase C) — MODELED
`edge_ai/training/egypt_load.py`; assumptions (also in `reports/egypt_load_model.json`):
- base 6 kWh/day for 4 residents; shape = 0.5 × UCI quarter-hour median shape + 0.5 × Egyptian activity pattern (evening peak 19:00–00:00, late nights);
- weekend **Friday/Saturday** (later morning, +8 %);
- **Ramadan** from the Umm al-Qura calendar (`hijridate`, ±1 day vs Egypt's announcement), sunset and Fajr (19.5°) from `astral`, local Africa/Cairo: daytime ×0.7, iftar peak ×1.7 for 90 min, activity to 01:30, suhoor before Fajr;
- AC from Cairo hourly ERA5 temperature: 0.93 kW per HP, demand clip((T−26)/14), use probability by hour, ×0.6 per extra unit; non-inverter = compressor cycling at full power (1 s inrush ×3 in 1 s data); inverter = modulating;
- water heater 0.8–3.2 kWh/day (warm→cold) in thermostat cycles, morning/evening draw;
- PF base 0.90 / AC 0.85 / heater 1.0, 220 V.
Default household (all **DEFAULT — NOT USER DATA**): 4 residents, 2 × 1.5 HP non-inverter AC, 1.5 kW heater.
Result 2021–2025 mean kWh/month: Jan 262, Apr 344, Jun 580, **Jul 695, Aug 682**, Sep 525, Dec 258; annual ≈ 4,990 kWh; shares base 43 % / AC 45 % / heater 12 %.
Calibration: NNLS fit of base and AC scale to bill kWh with per-month error report — implemented and tested on synthetic bills (recovers 0.8/1.2 within 0.05, MAE < 5 kWh). **No user bills → not calibrated (fit error: not available).**
Simulator: new house source **"Egypt model · modeled"** (generated `lib/simulator/egypt_house_profile.dart`, month × weekday/Fri-Sat tables) next to "UCI household (Paris)", selectable in the Simulator screen; feeds the Simulator and its forecast inputs.

## 5. Weather data provenance (Phase B)
| Dataset | Request | Cache | Status |
|---|---|---|---|
| Cairo 30.04 N 31.24 E, 2021-01-01…2025-12-31 hourly T2m | archive-api.open-meteo.com, timezone=GMT | `edge_ai/data/raw/open_meteo/cairo_archive_2021_2025.json` (+ `.meta.json`, sha256 b4b2c1e5…) | 43,824 h, 0 missing |
| Paris/Sceaux 48.78 N 2.29 E (UCI site), 2006-12…2010-11 | same | `paris_sceaux_archive_2006_2010.json` (sha256 3638b2b0…) | 35,064 h, 0 missing |
| Cairo 16-day forecast | api.open-meteo.com | — | **BLOCKED: connect timeout (2 attempts)**; client implemented and fixture-tested; climatology used instead |
License: Open-Meteo CC BY 4.0, ERA5 (Copernicus). Times requested in UTC and converted with the IANA database (`zoneinfo` + `tzdata`) to Africa/Cairo — Egypt's 2023 DST switches are tested (UTC+2 → +3 on 2023-04-28, back on 2023-10-27). Cooling degree hours, base 24 °C (configurable).

## 6. Anomaly detector — before vs after (Phase E1 + hardware correction)
Egyptian labeled dataset (`build_dataset_egypt.py`, MODELED house + SIMULATED feeder): 220 sessions / 381 h; train 2021–22, val 2023, test 2024; per-session nominal 214–226 V, summer-evening sag (1 % quantile of normal under-load voltage 202–206 V), AC inrush, Ramadan sessions; brownouts < 190 V excluded from "normal".

Shipped = ML + all rules, REAL view (EV-only: no house current). Test splits:

| | Run 3 model v1 | **Run 4 model v2** |
|---|---|---|
| False alarms / 10 h — Egyptian test (119 h normal) | **25.55** (305) | **0.34** (4) |
| … summer evenings / Ramadan / sessions with V < 210 V | 48.1 / 10.2 / 34.6 | 0.0 / 1.0 / 0.0 |
| False alarms / 10 h — Run 3 UCI test (116 h) | 0.43 | **0.00** |
| Egyptian test detected: fluct / sag / creep / off / implausible / stale | 9/11, 11/12, 8/8, 10/10, 12/12, 13/14 | 9/11, 11/12, 8/8, 10/10, 12/12, 13/14 |
| UCI test detected (same classes) | 10/10, 15/15, 12/13, 10/10, 9/9, 9/9 | 10/10, **14/15**, 12/13, 10/10, 9/9, 9/9 |
| Creep: median latency / A left before 22 A (UCI test) | 77 s / 4.2 A | **256 s / 0.76 A** |
| over_limit (SIM only, Egyptian test) | 10/10 | 10/10 |

Tolerance (documented): ≤ 1 episode lost per class vs v1 → met (UCI sag 15→14). Requirement "FP on Egyptian normal ≤ Run 3 limit (1 / 10 h)" → met (0.34).
**Trade-off:** the Run 3 benefit of ML (early creep warning with ~4 A margin) is gone: to stay ≤ 0.5 alarms / 10 h on Egyptian validation the ML threshold rose (K-means 4, threshold 95.9), and creep is now caught by the rule at ~21 A.
**Process honesty:** iteration 1 (threshold on the union of validation sets, a-priori sag rule 1.2 V) gave 2.60 / 10 h on the Egyptian test; iteration 2 (threshold must hold on **each** validation domain; sag-rule V-std threshold re-tuned on validation to 2.0 V) was chosen on validation only, but the **test split had been seen once before**.
Model v2: K-means k = 4, 16 parameters, ≈ 0.7 KB flash / 0.9 KB RAM; label `MODEL: PUBLIC+SYNTHETIC+MODELED-EGYPT DATA`. Exported to `AnomalyModel.h`; C ↔ Python SIM stream 2845/2845 frames identical (10 warnings; v1 gave 13). C `RuleConfig::sagVstd` 1.2 → 2.0 V.

## 7. Monthly forecast (Phase E2/E3)
v2 = level × day-of-week × (1 + a·ΔCDD + b·ΔHDD + r·ΔRamadan); future-day temperature from climatology (deployable) or actual (oracle, upper bound). MAE of the month-end total, kWh (6 elapsed-day checkpoints):

| Dataset | Split | v2 climatology | v2 oracle weather | Baseline MTD/k×days | Run 3 v1 |
|---|---|---|---|---|---|
| UCI + Paris weather (**real consumption**) | val 2009 (11 m) | 59.9 | 56.6 | **54.3** | 52.0 |
| | test 2010 (6 m) | **41.8** | 45.1 | 48.9 | 50.4 |
| Egypt model (**MODELED**, sanity check only) | val 2023 | 21.1 | 15.1 | 22.0 | — |
| | test 2024–25 | 25.7 | 12.8 | 30.7 | — |
| User bills | — | not provided | | | |

Decision rule (fixed before evaluation): ship v2 only if it beats the baseline on validation **and** test of real consumption. It loses on validation → **baseline shipped** (`forecast-v2.0.0-baseline`). The Egypt-model gains are not evidence (data generated from the same temperatures).
**Segment-crossing probability:** empirical month-end relative-error quantiles (5–95 %, by days elapsed, Egyptian-model training months) → P(total > 50/100/200/350/650/1000 kWh); tails clamped to 2.5 % / 97.5 %. Dart port `lib/forecast/crossing_forecast.dart` matches the Python golden vectors; shown on the Cliff card. The backend `/api/app/forecast` still serves v1 (not changed, not deployed).

## 8. Egyptian grid behaviour and outage/restore (Phase D, all SIMULATED)
New Simulator presets: summer evening (Egypt house model, July, source sags to 212 V → ~209 V at the box), brownout (source to 186 V → **VA-Protector trip at 190 V** cuts the supply; reconnect after 60 s of ≥ 200 V), outage 90 min → restore, outage → **265 V surge for 3 s** on restore.
**Behaviour found (firmware, unchanged):** grid loss (2 voltage windows below 150 V) ends the session (`GRID_LOST`, contactor OFF, authorization and START token cleared); on restore the state is IDLE (or FAULT if a blocking fault is active) with "charging does not resume automatically". A full power loss reboots the ESP32 → relay OFF at boot. A restore surge > 253 V raises the debounced `VOLTAGE_OUT_OF_RANGE` fault while IDLE; it clears itself. **Safe: no silent resume.** The virtual wallbox reproduces this.
**Open issue (unchanged, needs your decision):** the firmware trips charging below **207 V** (EN 50160). The modeled Egyptian evening sag reaches ~200–206 V at the box, so real evening sessions would be ended by the firmware even though the detector no longer flags them. The summer-evening preset therefore sags only to ~209 V.

## 9. App localization (Phase F)
- `flutter_localizations` (SDK) + dependency-free string tables `lib/l10n/l10n.dart`; **Arabic (ar-EG) default with RTL**, English in Settings → Egyptian household → Language. Missing-Arabic-key check is a test (0 missing).
- EGP as ج.م with Arabic-Indic digits, Egyptian month names, day-first dates (`LocaleFmt`). Time zone: the app uses the phone's OS zone (Africa/Cairo via the OS IANA database on Egyptian phones) — no fixed offset anywhere.
- New screens: Household profile (fills `egypt_household_profile.json`: meter type, coded rate, service fee, residents, ACs, heater, battery, charger setting, bills, meter readings; validation; "copy JSON"), Bill check, Cliff card, tariff-table picker.
- Labels: `SIMULATED`, `ESTIMATE`, `DEFAULT — NOT USER DATA`, `UNCALIBRATED`, `UNVERIFIED`; Simulation banner shows Arabic + the unchanged English line.
- **Translated:** navigation tabs, simulation banner, Settings group/tile titles used most, Cost-tab Egyptian parts, all new Egyptian screens, Simulator house-source chips, LM-disabled text. **Not yet translated (render English inside the RTL layout):** Dashboard details, Twin, Sessions, Charger, Assistant, Edge-AI, Simulator controls, tariff editor and older Settings subtitles — Run 5 visual QA item.

## 10. Files changed
**New:** `edge_ai/config/egypt_household_profile.json`; `edge_ai/training/{open_meteo,egypt_calendar,egypt_load,build_dataset_egypt,train_anomaly_egypt,train_forecast_egypt,export_forecast_v2}.py`; `edge_ai/tests/test_egypt.py`, `tests/fixtures/open_meteo_cairo_subset.json`; `edge_ai/models/{anomaly_model_v2,forecast_v2,forecast_vectors_v2}.json`; `edge_ai/reports/{anomaly_metrics_v2,forecast_metrics_v2,egypt_load_model}.json`, `train_anomaly_egypt.log`, `fw_build_run4.log`; `edge_ai/data/raw/open_meteo/*`, `data/processed/{egypt_load_1min.csv.gz,egypt_daily_kwh.csv,egypt_*.csv.gz,egypt_dataset.meta.json}`; app `lib/l10n/l10n.dart`, `lib/models/tariff_versions.dart`, `lib/egypt/{household_profile,bill_check,cliff}.dart`, `lib/forecast/{crossing_forecast,forecast_v2_model*}.dart`, `lib/simulator/egypt_house_profile.dart*`, `lib/screens/egypt/{household_profile_screen,bill_check_screen,cliff_card}.dart`, `test/egypt_run4_test.dart`, `test/fixtures/forecast_vectors_v2.json*` (* generated).
**Modified:** firmware `src/config.h`, `smartcharge_wallbox.ino`, `src/core/WallboxController.{h,cpp}`, `src/net/{Protocol,SerialConsole}.cpp`, `src/ui/DisplayUi.{h,cpp}`, `src/anomaly/{AnomalyRules.h,AnomalyTask.cpp,AnomalyModel.h*,AnomalySimStream.h*}`, `test/test_anomaly/test_anomaly.cpp` (+4 checks; the vstd positive case now uses 6 V dips because the threshold is 2.0 V), `docs/DEMO_GUIDE.md`; edge_ai `training/{common,rules,export_c,run_all}.py`, `tests/test_parity.py` (shipped model), `FEATURES.md`, `CALIBRATION_AND_RETRAINING.md`, `reports/sim_stream_expected.csv*`; app `pubspec.yaml/.lock` (+flutter_localizations), `app.dart`, `state/{app_settings,cost_tracker}.dart`, `screens/{shell/app_shell,simulator/simulation_banner,simulator/simulator_screen,settings/settings_screen,cost/cost_screen,dashboard/hero_section}.dart`, `simulator/{sim_config,virtual_wallbox,virtual_wallbox_service}.dart`, `models/wallbox_status.dart` (doc), `lib/edge_ai/sim_replay_data.dart*`, `test/edge_ai_test.dart` (expected replay warnings 13 → 10 = new C result).
Backend: none. DB migrations: none. New env vars: none.

## 11. Tests (commands and actual results)
```
cd D:\app\edge_ai ; python -m pytest -q tests            -> 62 passed, 1 skipped (EDGE_AI_SLOW full retrain)
g++ ... test_anomaly.cpp + anomaly/*.cpp ; t sim_stream_expected.csv -> 51/51 checks
test_load_manager 20/20 · test_relay_logic 69/69 · test_power_calc 4/4 (with PowerCalculator.cpp)
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs ... -> EXIT 0, 1,355,171 B (68 %), RAM 91,504 B
cd D:\app\cloud ; npm test                               -> 83/83
cd D:\app\smartcharge ; flutter analyze                  -> No issues found!
flutter test                                             -> +244: All tests passed! (216 + 28 new)
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 -> built 56.9 MB, sha256 98b2b2a4…a928dcbd8 (not installed on a phone)
flutter build web --release                               -> built (build/web)
```
Phase G coverage: 1 boundaries 50/100/200/350/650/1000 ±1, cliff, fee, coded, versions by month (Dart); 2 bill validation (Dart); 3 Open-Meteo fixture, GMT guard, DST 2023 both directions, DST-gap series (Python); 4 AC vs temperature, inverter vs non-inverter, Fri/Sat weekend, Ramadan iftar peak at computed sunset, NNLS calibration (Python), Egypt house tables (Dart); 5 brownout trip/reconnect, outage/restore no resume, surge, summer sag (Dart) + the existing isolation tests iterate over **all** presets including the 4 new ones (0 physical frames); 6 v2 FP ≤ 1 / 10 h + tolerance (Python), C rule tests EV-only (C++); 7 forecast vectors + decision rule (Python, Dart); 8 Arabic default/RTL, English LTR, profile validation, Arabic cliff sentence, bill-check screen, 0 missing keys (Dart); 9 regression above.

## 12. Limitations
- Everything Egyptian is **modeled**: load components, feeder voltage, Ramadan behaviour; no Egyptian measured household data; no user bills → uncalibrated.
- Tariff tables unverified against an official document; three conflicting sources (§2).
- Ramadan from Umm al-Qura (±1 day); Fajr convention 19.5° assumed.
- Open-Meteo forecast endpoint blocked from this network; climatology used.
- Anomaly: synthetic anomalies; the early-creep ML advantage was traded for the Egyptian false-alarm limit; test split seen twice.
- Forecast: weather features did not help reliably on real data; probabilities come from modeled Egyptian error spread.
- Partial Arabic translation of older screens; Android rendering and screenshots not checked in this run (Run 5).
- Firmware 207 V lower limit vs Egyptian evening voltage: open decision.
