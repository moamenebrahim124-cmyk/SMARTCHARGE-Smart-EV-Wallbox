# Results (report-ready tables)

Every number below is copied from a run report or a test/metrics file; the source is given under each table. Anomalies are synthetic; normal data is public (UCI) or MODELED (Egypt); nothing was measured with this project's sensors.

## 1. Anomaly detection — per class, held-out test splits
Episodes detected / episodes. "Shipped" = ML + all rules.

**Run 3 (UCI test split, 116 h normal data)**

| Class | Baseline rules | ML only | Shipped v1 |
|---|---|---|---|
| current_fluctuation | 10/10 | 10/10 | 10/10 |
| voltage_sag_under_load | 14/15 | 15/15 | 15/15 |
| overcurrent_creep | 12/13 | 12/13 | 12/13 (median 77 s, 4.2 A before 22 A) |
| current_while_off | 10/10 | 0/10 | 10/10 |
| implausible_values | 9/9 | 7/9 | 9/9 |
| dropout_stale | 9/9 | 4/9 | 9/9 |
| over_limit (SIM-only since Run 4) | 12/12 | 12/12 | 12/12 |
| **False alarms / 10 h** | **0.00** | 0.43 | **0.43** |

Source: `edge_ai/reports/anomaly_metrics.json` (`test`), Run3_Report.md §5.

**Run 4 (EV-only REAL view; Egyptian test split 2024, MODELED, 119 h normal; UCI test as above)**

| | v1 on Egyptian test | **v2 on Egyptian test** | v1 on UCI test | **v2 on UCI test** |
|---|---|---|---|---|
| current_fluctuation | 9/11 | 9/11 | 10/10 | 10/10 |
| voltage_sag_under_load | 11/12 | 11/12 | 15/15 | 14/15 |
| overcurrent_creep | 8/8 | 8/8 | 12/13 | 12/13 |
| current_while_off | 10/10 | 10/10 | 10/10 | 10/10 |
| implausible_values | 12/12 | 12/12 | 9/9 | 9/9 |
| dropout_stale | 13/14 | 13/14 | 9/9 | 9/9 |
| **False alarms / 10 h** | **25.55** | **0.34** | 0.43 | **0.00** |
| Creep: median latency / margin to 22 A | 180 s / 0.88 A | 237 s / 0.82 A | 77 s / 4.2 A | 257 s / 0.76 A |

False alarms by condition (v1 → v2, Egyptian test): summer evenings 48.1 → 0.0; Ramadan 10.2 → 1.0; sessions with V < 210 V 34.6 → 0.0.
Source: `edge_ai/reports/anomaly_metrics_v2.json` (`before_run3_model_v1`, `after_v2`), Run4_Report.md §6.

## 2. Monthly forecast vs baseline (MAE of the month-end total, kWh)

| Data | Split | Run 3 v1 | v2 weather (deployable) | v2 weather (oracle) | Baseline MTD/k×days |
|---|---|---|---|---|---|
| UCI + Paris weather (real consumption) | val 2009 | 52.0 | 59.9 | 56.6 | 54.3 |
| | test 2010 | 50.4 | 41.8 | 45.1 | 48.9 |
| Egypt model (MODELED, sanity only) | val 2023 | — | 21.1 | 15.1 | 22.0 |
| | test 2024–25 | — | 25.7 | 12.8 | 30.7 |

Shipped: **baseline** (v2 lost on validation of real data) + segment-crossing probabilities. Source: `edge_ai/reports/forecast_metrics_v1.json`, `forecast_metrics_v2.json`, Run4_Report.md §7.

## 3. Tariff and bill validation (updated Run 7)

| Item | Result |
|---|---|
| **User's July 2026 bill** (postpaid, 352 kWh, 462.0 EGP) with the pre-August table | energy 200×0.95 + 150×1.55 + 2×1.95 = **426.4 EGP** + fixed **≈ 35.6 EGP** = **462.0 EGP (error 0.00)** — Dart `run7_test.dart`, Python `test_run7.py`, backend `run7.test.js` |
| Fixed monthly charges | ≈ 35.6 EGP = 462.0 − 426.4 (one bill; ≈) |
| Current table from 2026-08-01 (≈) | 0.68 / 0.87 · 1.00 / 1.73 / 2.18 · 2.35 (all kWh) · 2.89 (all kWh) — not yet checked against a post-August bill |
| Segmented rule boundary tests (50/100/200/350/650/1000 ± 1 kWh), versions by month | pass (`egypt_run4_test.dart`, `run7_test.dart`, `test_run7.py`, `run7.test.js`) |
| 650 kWh cliff, current table | first kWh above 650 adds ≈ **416.35 EGP** (651 × 2.35 − 1,113.5) |
| Earlier "Aug 2026 EgyptERA" reconstruction | manual-only since Run 7 (conflicts with the user's current table) |

## 3b. Bill calibration (Run 7) — approximate household kWh (≈, NOT bills)
Model `edge_ai/training/egypt_load.py` with ≈ defaults (4 residents, 2 × 1.5 HP non-inverter AC, 1.5 kW water heater),
real Cairo hourly temperature (Open-Meteo ERA5 archive 2025-11-01 … 2026-10-24). Uncalibrated July 2026 = 679.5 kWh →
one scale factor for base + AC **k = 0.5002** so July = 352 kWh exactly. ≈ bill = tariff of that month + ≈ 35.6 EGP.

| Month | T mean °C | ≈ kWh | of which base / AC / heater | ≈ bill EGP |
|---|---|---|---|---|
| 2025-11 | 22.5 | 167.7 | 86.7 / 30.3 / 50.7 | 194.91 |
| 2025-12 | 17.2 | 161.6 | 89.3 / 0.9 / 71.4 | 189.12 |
| 2026-01 | 16.1 | 167.3 | 89.4 / 0.5 / 77.3 | 194.53 |
| 2026-02 | 18.6 | 147.8 | 80.4 / 8.4 / 58.9 | 176.01 |
| 2026-03 | 17.9 | 162.1 | 88.4 / 4.2 / 69.5 | 189.59 |
| 2026-04 | 22.7 | 178.7 | 86.6 / 41.1 / 51.0 | 205.36 |
| 2026-05 | 26.0 | 240.6 | 89.3 / 111.0 / 40.2 | 288.53 |
| 2026-06 | 30.0 | 293.1 | 86.4 / 181.3 / 25.4 | 369.91 |
| **2026-07 (real bill)** | 31.3 | **352.0** | 89.2 / 238.6 / 24.2 | **462.0** |
| 2026-08 | 31.4 | 358.1 | 89.1 / 244.6 / 24.4 | 512.76 (current table ≈) |
| 2026-09 | 28.9 | 270.0 | 86.4 / 155.2 / 28.5 | 356.70 (current table ≈) |
| 2026-10 (24 days of weather, scaled) | 24.4 | 192.0 | 89.1 / 56.1 / 46.9 | 227.60 (current table ≈) |

Stored separately: `edge_ai/config/egypt_monthly_kwh_approx.json`, `smartcharge/lib/egypt/approx_monthly_kwh.dart`;
report `edge_ai/reports/bill_calibration_run7.json`. Only one bill exists, so the fit has **no validation month**: the
other months are model output, not evidence. Used as the household kWh of the app's monthly forecast until the user
enters a value.

## 4. Memory budget (ESP32, `min_spiffs`, core 3.3.12)

| Build | Flash (app) | Static RAM |
|---|---|---|
| Before Run 3 | 1,319,667 B (67 %) | 91,944 B |
| Run 3 (anomaly v1, SIM) | 1,354,839 B (68 %) | 93,168 B |
| Run 4 (v2, no house CT) | 1,355,171 B (68 %) | 91,504 B |
| Run 5 (backup/restore, CT config, partition report) | 1,361,083 B (69 %) | 91,520 B |
| Run 6 (undervoltage, comm-loss buffer, stack watermark) | 1,373,199 B (69 %) | 93,768 B |
| **Run 7 (STOP always accepted)** | **1,373,203 B (69 %)** of 1,966,080 | **93,768 B** of 327,680 |
| Default partition table | does not fit / now fails by design (`#error`) | |

Anomaly model: K-means 4, 16 parameters, ≈ 0.7 KB flash / 0.9 KB RAM; task stack 6 KB. Inference time on the device: **not measured**.
Sources: `edge_ai/reports/fw_build_run3*.log`, `fw_build_run4.log`, `fw_build_run5.log`, `fw_build_run5_default_partition.log`, `fw_build_run6.log`, `fw_build_run7.log`.

## 5. Filesystem / partition
Firmware uses **no filesystem** (no SPIFFS/LittleFS, no web assets on flash): 0 B of the 128 KB `min_spiffs` SPIFFS. All persistent data is in NVS (`cards` ≤ 10 × 40 B, `wallbox`, `sensorcal`, `wifi`, `cloud`), which sits at 0x9000 / 20 KB in both the default and `min_spiffs` tables.

## 6. Tests (final verification, Run 7 — v1.5.0)
Logs in `edge_ai/reports/*_run7.log`.

| Suite | Result |
|---|---|
| Python (`edge_ai/tests`, `EDGE_AI_SLOW=1`, nothing skipped) | **71 passed** |
| Native C++ (g++) | comm link 36/36 · undervoltage 32/32 · anomaly 51/51 (with SIM stream) · load manager 20 · relay logic 69 · power calc 7 (with bench window `sensor_dump_rewired.csv`) · CT config 10 |
| Backend (`npm test`) | **90/90** |
| Flutter (`flutter test`) | **267 passed**, 1 skipped = the visual-QA capture tool, which was then run on its own (`--dart-define=CAPTURE=true`) and **passed** (120 screenshots in `Edge AI/screenshots/run7/`) |
| `flutter analyze` | No issues |
| Firmware build (`sketch.yaml`, min_spiffs) | EXIT 0, 1,373,203 B (69 %) — compile only, not flashed |
| Release APK / web | APK 57.2 MB, sha256 `2571f00c7798313678ee227d2a8ab5938c33c613b63e93540614cda652a3f882` (= `Final/SmartCharge-1.5.0.apk`) / web built (version 1.5.0+6); both carry `CLOUD_URL` = the live backend URL |
| Backend bundle | `.deploy/fn_run7/index.mjs` sha256 `eff7151064015f2256f31465d80ffdf9d5eb9f5a0163a89d7dd01d348784bbfe`; local smoke 8/8 — **not deployed** |

## 7. Visual QA (Flutter renders, 120 screenshots)
2 languages × light/dark × phone 390×844 / tablet 820×1180 × 15 screens; `Edge AI/screenshots/{before,after}/` + `qa_report.json`.

| Check | Before | After |
|---|---|---|
| Layout overflow errors | 0 | 0 |
| Screens without the simulation banner | 6 (sub-pages) | 0 |
| Arabic nav labels / buttons / app-bar titles | boxes (no Arabic glyphs: style without font family) | Arabic rendered |
| English strings left in Arabic shell (all tabs) | 123 | 93 |
| … Simulator / Demo / Edge AI / Tariff / About | 30 / 15 / 17 / 17 / 23 | unchanged |
| Badges seen | SIMULATED, ESTIMATE, UNCALIBRATED, DEFAULT — NOT USER DATA (+ Arabic forms) | Run 7: SIMULATED, UNCALIBRATED, **≈ Approx. / تقريباً** (`screenshots/run7/qa_report.json`) |
