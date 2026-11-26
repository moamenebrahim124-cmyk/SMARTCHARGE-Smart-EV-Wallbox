# Run 3 Report — Anomaly Detection and Edge AI on the ESP32

Date: 2026-10-27 · Scope: `edge_ai/` (new), `firmware/` (new module + minimal hooks), `cloud/`, `smartcharge/`.
**ESP32 not flashed, no hardware command sent, nothing deployed.** Firmware was only compiled.

Backup (taken before the first edit): `D:\app\_backup_pre_run3_anomaly_20261027\` (firmware `smartcharge_wallbox.ino` + `src/` + `test/`, app `lib/` `test/` `pubspec.yaml` `assets/`, backend `lib/` `test/` `index.mjs` `package.json`; 228 files).

## Mandatory statements
- Normal behaviour is derived from **public datasets measured on other households and chargers** — here the UCI household (France); Caltech ACN-Data could not be downloaded (see §2) — **not from this project's sensors**.
- Anomalies are **synthetic**. The model is **not validated against real electrical faults or this project's calibrated sensors**.
- **PF accuracy is limited by sequential ADC sampling and uncalibrated sensors** (`edge_ai/FEATURES.md`).
- The detector is **advisory** and does **not** replace hardware protection (MCB C25, RCCB 30 mA Type A, VA-Protector OC 22 A / OV 250 V / UV 190 V, emergency stop) or the firmware safety state machine.

## 0. Prerequisites
- Run 1 verified complete (`Run1_Report.md`: SIM/REAL isolation, `PhysicalCommandGate`, 158/158 tests). Run 2 also complete (`Run2_Report.md`, 204 Flutter / 78 backend tests). Both suites re-run green before and after this run (§8).
- This run started from scratch after the usage-limit interruption: no Run 3 file or backup existed on disk.

## 1. Summary
| Item | Result |
|---|---|
| Datasets | UCI 235 downloaded + checksummed; **ACN-Data BLOCKED** (HTTP 401, API token needed) → EV session shapes SYNTHETIC |
| Labeled dataset | 240 sessions / 398 h of 1 s frames, 8 classes, split by time **and** session |
| Chosen on-device model | **K-means (k = 4)** distance on 4 features + depth-6 class tree; 16 centroid params, ~0.7 KB tables |
| Test-split result (shipped = ML + all rules) | every episode detected for 7/8 classes, overcurrent creep 12/13; **0.43 false alarms / 10 h** on 116 h of held-out normal data (requirement ≤ 1) |
| ML vs baseline | ties on fluctuation; better on sag (15/15 vs 14/15) and much earlier on creep; costs 0.43 vs 0 false alarms / 10 h (§5) |
| Forecast | held-out 2010 MAE **50.4 kWh** (≈ 6.6 % of a 763 kWh month) vs naive 48.9 kWh — **no improvement over naive** (§6) |
| Firmware build | compiles (default SIM source); flash +35,172 B, static RAM +1,224 B (§7) |
| Tests | native C++ 47/47 · Python 45/45 · backend 83/83 · Flutter 216/216 · analyze clean · APK + web build OK |

## 2. Datasets (Phase B)
| Dataset | Source / citation | License | Status |
|---|---|---|---|
| UCI Individual Household Electric Power Consumption (id 235) | Hebrail, G. & Berard, A. (2006). UCI ML Repository. DOI 10.24432/C58K54. `https://archive.ics.uci.edu/static/public/235/…zip` | CC BY 4.0 | Downloaded 2026-10-26, zip sha256 `9f84b46ade8a2d8e1286ec4b2b6c2987a45a755c59f263be3b3b3d10dfbda3ff` (pinned in `data/raw/CHECKSUMS.json`) |
| Caltech ACN-Data | Lee, Z. J., Li, T., Low, S. H. (2019). ACN-Data… ACM e-Energy '19. `https://ev.caltech.edu/dataset` | ACN terms (free registration, citation) | **BLOCKER:** API returns 401 without a registration token. Script supports `ACN_API_TOKEN`; rerun when available. Pilot signal would not be used (no Control Pilot). |

Download note: this Python's bundled CA store rejected the UCI certificate ("certificate has expired"); the script verifies TLS with the Windows certificate store (`truststore`), and never disables verification.

**Missing values (UCI):** source has 25,979 missing minutes = **1.252 %** (documented ~1.25 %). Re-gridded to every minute; gaps ≤ 5 min linearly interpolated and flagged (76 min); longer gaps (25,903 min) excluded (`valid = 0`). Daily kWh only for days with ≥ 90 % coverage (1,418 valid days).

Every file has `<file>.meta.json` (source, URL, license, citation, download date, sha256, transformations); every frame carries `prov_house = PUBLIC-REAL:UCI-235`, `prov_ev = SYNTHETIC`, and `prov_anomaly = SYNTHETIC` on anomalous frames.

## 3. Transformations and labeled dataset (Phases C–D)
- UCI 1-min → 1 s: linear interpolation between minute centres.
- House-main current = UCI `Global_intensity` + EV current (as the firmware load manager sees the main). Normal sessions only where the house stays ≤ limit − setting − 4 A (the load manager would not pause).
- Voltage: per-session nominal U(222, 234) V + 0.8 × (UCI voltage − its session mean); V = source − (house + EV) × 0.09 Ω (the Run 1 Simulator's model).
- **EV current (SYNTHETIC, since ACN is blocked):** 16 A / 20 A charger setting × 0.95–1.0, 2–6 s ramp, ripple, thermal drift, CC-CV taper in 60 % of sessions, 1–5 min car-side pause in 10 %.
- **Sensor noise (SYNTHETIC):** per-session CT gain σ 2 %, ZMPT gain σ 1 %, 1 s jitter 0.04 A / 0.25 V, CT floor 0.3 A (firmware `kCtPersistA`), PF skew from sequential ADC (`FEATURES.md`).
- **Anomalies (SYNTHETIC):** 2–3 episodes per anomalous session — charger cycling / unstable regulation; loose-contact resistance 0.4–1.5 Ω with arcing dips; creep 0.3–2 A/min towards 21.6–22.4 A; current 10–120 s after OFF (welded contact); implausible (0 V with current, > 285 V, < 145 V, NaN, saturated ADC); missing / frozen frames; house + EV 41–50 A.
- Splits: train = UCI time 2006-12 … 2008, 120 sessions / 202 h; val = 2009, 50 / 74 h; test = 2010, 70 / 122 h. No UCI minute is used twice; session IDs are disjoint (tested).
- Feature-level CSV + JSON metadata (seed 20261027, generator `run3-dataset-1.0.0`). Waveform level: not generated as separate files. The C-side detector is instead tested on the exact 1 s frames compiled into flash; window RMS still comes from the existing `PowerCalculator`, unchanged and still host-tested.
- Features (one definition in C, Python mirror, parity-tested): per 1 s Vrms, Irms_ev, Irms_house, P, S, PF, contactor; per 10 s std / range of Irms_ev, V-vs-I slope, V std, and **detrended std** (added — see §5); per 60 s current trend.

## 4. Baseline rules (Phase E)
Rules only (no ML): `CURRENT_WHILE_OFF` (> 1 A for 3 s with contactor OFF), `IMPLAUSIBLE` (V < 150 / > 280 V, NaN, saturated, > 1 A at < 50 V), `DROPOUT_STALE` (2 missing frames or 3 identical frames), `OVER_LIMIT` (house main > 40 A for 5 s), `ABS_OVERCURRENT` (> 22 A for 2 s). Pattern baselines: creep > 21 A for 5 s, fluctuation std > 1 A, sag slope ≤ −0.5 V/A or V std ≥ 1.2 V, after 12 s under load. These a-priori thresholds ship. Thresholds tuned on validation overfit (2.33 false alarms / 10 h on test) and are reported only.

## 5. ML (Phase F1) — per-class metrics on the **test** split
Candidates (trained on train-split clean normal frames under load, threshold picked on validation so alarms ≤ 0.5 / 10 h): K-means k = 4 / 8 / 16 and a 4-8-3-8-4 autoencoder (numpy). All four reached the same validation detection (0.889); **K-means 4 was selected as the smallest**. Alarm = 5 consecutive anomalous 1 s windows. Episode = detected if an alarm fires inside it (+10 s grace).

| Class | Baseline rules (a priori) | ML only | **Shipped: ML + all rules** |
|---|---|---|---|
| current_fluctuation | 10/10, 7.5 s | 10/10, 6.5 s | **10/10**, 6.5 s |
| voltage_sag_under_load | 14/15, 36 s | 15/15, 36 s | **15/15**, 36 s |
| overcurrent_creep | 12/13, 256 s, **0.76 A** left to 22 A | 12/13, 80 s, **4.2 A** left | **12/13**, 77 s, 4.2 A left |
| current_while_off | 10/10 (rule) | 0/10 | **10/10** |
| implausible_values | 9/9 (rule) | 7/9 | **9/9** |
| dropout_stale | 9/9 (rule) | 4/9 | **9/9** |
| over_limit | 12/12 (rule) | 12/12 | **12/12** |
| **False alarms / 10 h** (116 h held-out normal; 71.5 h clean sessions) | **0.00** | 0.43 | **0.43** (5 alarms; clean sessions 0.42) |

(episodes detected, median time to alarm.) **Honest comparison:** ML does not beat the rules on fluctuation (tie). It is slightly better on sag (one more episode, window recall 0.82 vs 0.67). It is clearly better at **early** creep warning: median alarm with 4.2 A to spare vs 0.76 A. The cost is 0.43 vs 0 false alarms / 10 h. The rules-only classes stay rules. Class-name accuracy of the tree on ML-detected pattern frames: 94.8 %. The baseline keeps running alongside the ML component in firmware.

What changed during development (all choices made on train/val, never on test): log-compressed features; trend gated until 60 s under load; FP counted outside a 60 s post-episode window (rolling-window lag); `std_i10` replaced by the detrended `rstd_i10` as ML input, after every early false alarm turned out to be the normal CC-CV taper start; same 12 s warm-up for the baseline pattern rules (otherwise they fired at every ramp-up).

Reproducibility: fixed seeds. The full pipeline re-run from raw data regenerated byte-identical firmware/app/backend artefacts (timestamps aside). K-means centroids match to 1e-16 (multithreaded summation, not bit-identical); `EDGE_AI_SLOW=1` test retrains and compares.

## 6. Monthly forecast (Phase F2)
Scale-free model: remaining days = recent level (dow-adjusted) × day-of-week factor (+ optional per-month trend). Window and trend chosen on **validation (2009)**: 14-day level, trend **off** (the trend version won on test but lost on validation, so it was rejected).

| Held-out test (2010-01 … 06, 6 full months) | day 3 | day 5 | day 10 | day 15 | day 20 | day 25 | all |
|---|---|---|---|---|---|---|---|
| model MAE (kWh) | 77.9 | 67.1 | 43.3 | 54.7 | 32.8 | 26.6 | **50.4** |
| naive MTD/k × days | 82.0 | 63.8 | 39.7 | 48.3 | 33.7 | 25.7 | **48.9** |

Validation: 52.0 vs 54.3 kWh. **Conclusion: the forecast is about as accurate as straight-line extrapolation; it does not add value on this data.** It is shipped as the pipeline that will take own data (`--input own_daily.csv`, no code change), with a 10–90 % range. Tier: the app applies the existing `ElectricityTariff.bracketIndexFor` / `nextThreshold` (one tariff implementation). The card is labelled `ESTIMATE` + `TRAINED ON PUBLIC DATA (UCI)` + input source. Backend `POST /api/app/forecast` (app token, pure computation) exists; the app uses the bundled Dart port (same golden vectors), so it works offline. In the app the month-to-date input is the user's monthly household estimate × elapsed + recorded EV kWh, which is circular until real daily data exists (stated on the card as `INPUT: MANUAL/SIM`).

## 7. Firmware (Phase G)
Module `src/anomaly/` (portable C++ except `AnomalyTask`). Detector, rules, features, policy and SIM source have no Arduino, GPIO, relay or controller reference (static test).
- `AnomalyTask`: FreeRTOS task **pinned to core 1**, priority 1, 6 KB stack, wakes every 100 ms, one detector step per second. Wi-Fi/TCP and the metering task stay on core 0. Note: Arduino `loop()` (which also draws the TFT) already runs on core 1 in this firmware; that is unchanged.
- Data source: `SIM` (default) replays 2,845 s of test-split clips (one per class + normal) from flash, 8 B/frame. `REAL` (`-DANOMALY_SOURCE=1`) aggregates live metering windows. No dynamic allocation in the detector.
- Output: telemetry `anomaly` block (score, class, rule flags, warn, features, `labels: ["MODEL: PUBLIC+SYNTHETIC DATA", "SIMULATED" | "UNCALIBRATED"]`, `advisory: true`); TFT line `AI(SIM): <class>` after 5 anomalous windows; serial `[anomaly]` line every 10 s.
- **Auto-pause: OFF by default** (`ANOMALY_AUTO_PAUSE 0`). When built ON: only for the REAL source, once per anomalous run after M = 30 windows, executed by `loop()` as `wallbox.pauseCharging()` under the controller lock. That is the existing state machine's PAUSE with its own validation; the module never touches the relay. SIM data never requests it (suppressed and logged).

**Hooks (every one):**
1. `smartcharge_wallbox.ino`: include; `AnomalyTask anomalyAi(metering)` + `anomalyTelemetry()` + `shortClass()`; `anomalyAi.begin()` after `metering.begin()`; in `loop()` under the existing lock `setInputs(contactorCommanded, houseLimitA)` + the pause-request → `pauseCharging()` hook; `ui.advisory` from the snapshot; one serial line in the 10 s report.
2. `src/net/Protocol.cpp`: declaration + one call `::anomalyTelemetry(doc["anomaly"]…)` (additive field).
3. `src/ui/DisplayUi.h`: `UiModel::advisory[32]`. `src/ui/DisplayUi.cpp`: advisory replaces the house line in `drawMeterStrip` (amber), 2 lines.

**Memory** (`esp32:esp32:esp32:PartitionScheme=min_spiffs`, core 3.3.12, same build cache):
| | Before (unmodified) | After (SIM source) | Δ |
|---|---|---|---|
| Flash (app) | 1,319,667 B (67 %) | 1,354,839 B (68 %) | **+35,172 B** (SIM stream 22.8 KB, model tables ≈ 0.7 KB, code ≈ 7 KB, telemetry 1.6 KB) |
| Static RAM | 91,944 B | 93,168 B | **+1,224 B** (+ 6 KB task stack from heap at start) |

Model alone ≈ 0.7 KB flash / < 1.2 KB RAM — within 50 KB / 20 KB. REAL-source variant (`-DANOMALY_SOURCE=1`): compiles, 1,354,955 B flash / 93,168 B static RAM.
**Inference time on hardware: not measured** (not flashed). Telemetry reports `stepUs` once the firmware runs on the device.

Pre-existing finding: the **default partition scheme no longer fits** the current firmware ("text section exceeds available space"). This was already the case before this run (CloudLink); `min_spiffs` is required, as the handoff notes.

## 8. App (Phase H)
New Edge-AI screen (Simulator header button and Settings → "Edge AI & data sources"): anomaly score chart (threshold line, warning shading), current class, rule-flag chips, provenance badges (`MODEL: PUBLIC+SYNTHETIC DATA`, `SIMULATED`/`UNCALIBRATED`, `ADVISORY`), disclaimer, monthly forecast card (`ESTIMATE`, `TRAINED ON PUBLIC DATA (UCI)`, predicted tier / boundary crossing), data sources & credits (UCI, ACN-Data, synthetic). In Simulator mode the persistent **SIMULATION MODE — NO REAL HARDWARE CONTROL** banner is shown, and the screen replays the same SIM stream as the ESP32 (13 warnings, identical to the C test). With a wallbox it shows the telemetry `anomaly` block; older firmware without it still decodes. Simulator: new house profile "UCI household · public data" (96 quarter-hour medians, train years). The Edge-AI and forecast code has no import path to any command/physical service (tested).

## 9. Calibration / retraining (Phase I)
`edge_ai/CALIBRATION_AND_RETRAINING.md`: calibrate with the existing `cal v|i1|i2 <factor>` / `meter` console commands against a reference meter and record constants; collect 5–10 REAL normal sessions + weeks of house data (`-DANOMALY_SOURCE=1`); retrain, re-threshold, bump version, change labels; compare FP rate and forecast MAE of the public vs own model. **Open item:** the code says the EV CT on GPIO34 is SCT-013-100 (user-confirmed comment), the Run 3 brief says SCT-013-050. Confirm before calibrating.

## 10. Files
- **New `edge_ai/`**: `training/{common,download_datasets,prepare_uci,build_dataset,features,rules,detector,train_anomaly,export_c,train_forecast,export_forecast,run_all}.py`, `tests/{conftest,test_data,test_features_rules,test_parity,test_models}.py`, `data/raw` (gitignored zip/txt + checksums/meta), `data/processed/*`, `models/{anomaly_model_v1,forecast_v1,forecast_vectors_v1}.json`, `reports/*`, `README.md`, `FEATURES.md`, `CALIBRATION_AND_RETRAINING.md`, `.gitignore`.
- **Firmware new**: `src/anomaly/{AnomalyTypes.h, AnomalyFeatures.h/.cpp, AnomalyRules.h, AnomalyDetector.h/.cpp, AnomalyPolicy.h, AnomalyDataSource.h/.cpp, AnomalyTask.h/.cpp, AnomalyModel.h*, AnomalySimStream.h*}`, `test/test_anomaly/test_anomaly.cpp`. **Modified** (hooks): `smartcharge_wallbox.ino`, `src/net/Protocol.cpp`, `src/ui/DisplayUi.h`, `src/ui/DisplayUi.cpp`. Build outputs: `build_run3_baseline/`, `build_run3/`, `build_run3_real/` (existing `build/` untouched).
- **Backend new**: `lib/forecast.js`, `lib/forecast_model.js*`, `test/forecast.test.js`, `test/forecast_vectors.json*`. **Modified**: `lib/mission_control.js` (handler), `lib/router.js` (route).
- **App new**: `lib/edge_ai/{anomaly_status,anomaly_feed,sim_replay_data*}.dart`, `lib/forecast/{monthly_forecast,forecast_model*}.dart`, `lib/screens/edge_ai/edge_ai_screen.dart`, `lib/simulator/uci_house_profile.dart*`, `test/edge_ai_test.dart`, `test/fixtures/forecast_vectors.json*`. **Modified**: `models/wallbox_telemetry.dart`, `services/esp32/esp32_codec.dart`, `state/wallbox_controller.dart`, `core/di/app_scope.dart`, `simulator/sim_config.dart`, `screens/simulator/{simulator_screen,simulator_panel}.dart`, `screens/settings/settings_screen.dart`.
(* = generated by the pipeline.) No DB migrations, no new environment variables (`ACN_API_TOKEN` is optional, local only).

## 11. Commands and actual results
```
cd D:\app\edge_ai
python training/run_all.py --skip-download        -> EXIT 0; artefacts identical to the first run
python training/download_datasets.py --verify     -> OK (via test)
EDGE_AI_SLOW=1 python -m pytest -q tests          -> 45 passed
cd D:\app\firmware\test\test_anomaly
g++ -std=c++14 -O2 -I../../smartcharge_wallbox/src test_anomaly.cpp ..\src\anomaly\{AnomalyFeatures,AnomalyDetector,AnomalyDataSource}.cpp -o t
./t ../../../edge_ai/reports/sim_stream_expected.csv   -> 47/47 checks (SIM stream: 2845/2845 frames identical to Python)
existing host tests: relay logic 69, load manager 20, power calc 7 checks, 0 failures
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs ... smartcharge_wallbox -> EXIT 0 (§7)
cd D:\app\cloud ; npm test                        -> tests 83, pass 83 (78 + 5 new)
cd D:\app\smartcharge ; flutter analyze           -> No issues found!
flutter test                                      -> +216: All tests passed! (204 + 12 new)
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 -> 55.0 MB, sha256 6d918a35…4176ed (not installed)
flutter build web --release                       -> built
```
Phase J coverage: 1–4 `test_data.py`; 5 `test_parity.py` (C vs Python on 8 test sessions: features within 1e-3 + 1e-4·|x| on ≥ 99.9 % of frames, flags/class/decision identical ≥ 99.9 %); 6 `test_features_rules.py` + C unit tests (positive + negative per rule); 7–9 `test_models.py`; 10 native tests + firmware build; 11 C policy tests + static hook test; 12 SIM never requests pause (C) + static no-GPIO test + app isolation test; 13 regression above.

## 12. Limitations
- No ACN data: EV session shapes are a synthetic CC-CV model, not real charger behaviour.
- One public household (French, larger load than a typical Egyptian home); voltage variation re-centred, not measured on the Egyptian grid.
- Anomalies are synthetic models of faults; real loose contacts, welded contacts or charger faults may look different. Detection rates above are on synthetic episodes only.
- Sag is detected through voltage dips/variation and current changes; a perfectly steady loose contact under constant current is not separable from a lower grid voltage without a no-load reference.
- Sensors uncalibrated; ADC channel skew assumed (33 µs), not measured; ZMPT/CT phase shifts not modelled.
- Inference time on the ESP32 not measured; no on-device run.
- Browser visual check of the Edge-AI screen not completed (the browser pane was hidden, so Flutter web did not paint). The screen is covered by widget tests only. Android rendering not checked.
- Backend forecast endpoint is local only (not deployed; needs authorization). The app uses its bundled port.
- Waveform-level synthetic dataset not produced as separate files (see §3).
