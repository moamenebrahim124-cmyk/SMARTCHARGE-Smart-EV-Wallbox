# Run 3 of 3 — Anomaly Detection and Edge AI on the ESP32

## Role
Act as a Senior Embedded ML (TinyML) Engineer, Data Engineer, and Embedded Systems Engineer.

## Prerequisite
Run 1 is complete (Simulator with `SIM`/`REAL` isolation). Run 2 is optional. Verify Run 1 before starting.

## Objective
Build an anomaly-detection pipeline that ends **on the ESP32** (edge AI):
public real data + synthetic anomalies → shared feature extraction → deterministic baseline → small ML detector → C export → firmware module running on the device from a `SIM` data source.

The project's own sensors are not working yet. **Normal behavior** is derived from **public real datasets** (household load and real EV charging sessions). **Anomalies** are synthetic, injected on top. The pipeline is designed so the project's own calibrated sensor data can replace the public data later through retraining.

The detector is **advisory**. It never replaces or bypasses hardware protection or the existing firmware safety state machine.

---

## Project Facts (authoritative — do not contradict)
- ESP32 DevKit (ESP-WROOM-32): ~520 KB SRAM, 4 MB flash, dual core, no AI acceleration. Firmware already runs TFT (8-bit parallel), RFID RC522 (SPI), Wi-Fi, and the web/app interface — respect the memory budget.
- Single phase, nominal 220–230 V, 50 Hz. Mode 2 portable charger, manually set to 16–20 A. Box switches ON/OFF only. No Control Pilot.
- Sensors (ADC1, not yet calibrated): ~~EV current SCT-013-050 → GPIO34; voltage ZMPT101B → GPIO35; house current SCT-013-100 → GPIO36.~~ **[Corrected 2026-11-17 (F10): the fitted EV sensor is SCT-013-100 "100A/1V" (100 A/V, internal burden) on GPIO34; there is NO house current sensor — GPIO36 is unused. See handoff.md §3a.]**
- ESP32 ADC samples channels **sequentially**, so V/I phase skew affects power factor. Account for it and document it.
- Hardware protection: MCB C25, RCCB 30 mA Type A, VA-Protector OC 22 A / OV 250 V / UV 190 V, emergency stop.
- Egyptian tariff is tiered by monthly household kWh (no time-of-use). Reuse the existing tariff module and tier-application rule.

---

## Phase A — Audit
Inspect the firmware structure (build system, tasks, existing ADC/RMS code, safety state machine, telemetry format), the Simulator from Run 1, the tariff module, and any existing validation logic. Reuse existing RMS code where it exists.

## Phase B — Public Real Datasets
Download and prepare two public datasets with a reproducible script.

### B1. UCI Individual Household Electric Power Consumption
- Source: UCI Machine Learning Repository, dataset id 235 (`pip install ucimlrepo` → `fetch_ucirepo(id=235)`, or the official download). DOI 10.24432/C58K54. License CC BY 4.0.
- Content: one household near Paris, Dec 2006 – Nov 2010, 1-minute averages of active/reactive power, voltage, current, sub-metering. ~1.25% missing rows — handle explicitly.
- Uses:
  - Realistic **house load profiles** for the Simulator and the `house current` channel.
  - **Normal** household-side features for the detector.
  - Training data for the **monthly consumption forecast** (Phase F2).

### B2. Caltech ACN-Data (EV charging sessions)
- Source: https://ev.caltech.edu/dataset (API; may require free registration / API token). If access is blocked, report the blocker and continue with UCI + synthetic EV sessions.
- Use the per-session **charging current time series** to build realistic **normal EV session shapes** (ramp-up, steady state, end-of-charge taper).
- Rescale to this project's single-phase Mode 2 charger at 16 A / 20 A settings. Document the transformation.
- **Do not use the pilot signal as a feature** — this box has no Control Pilot.

### Data handling
- Raw downloads in `data/raw/` (gitignored if large), derived data in `data/processed/`.
- Provenance metadata per file: source, URL, license, citation, download date, checksum, transformation steps.
- Every record carries a provenance label: `PUBLIC-REAL` (with source name) or `SYNTHETIC`.
- Never present this data as measurements from the user's house or sensors.

## Phase C — Labeled Dataset Builder
Extend the Simulator to build labeled datasets (CSV + JSON metadata: provenance, random seed, generator version).

- **Normal** windows are built from Phase B real profiles, with simulated sensor noise matching SCT-013 / ZMPT101B characteristics added on top (noise model documented and labeled synthetic).
- **Anomalies** are injected synthetically onto real-derived normal segments.

Two output levels:
1. **Feature level** (1 s windows) for training. Where the source resolution is 1 minute, interpolate/resample and document it.
2. **Optional raw waveform level** at the ESP32's actual sampling rate (synthesized from the profiles), so the firmware feature code can be tested on the same signals.

Classes:
| Label | Description |
|---|---|
| `normal` | real-derived 16 A / 20 A sessions + real house loads, voltage 200–240 V, sensor noise |
| `current_fluctuation` | charger cycling / unstable current |
| `voltage_sag_under_load` | voltage drop proportional to EV current (loose-connection signature) |
| `overcurrent_creep` | EV current drifting toward 22 A |
| `current_while_off` | EV current > threshold while contactor is commanded OFF (possible welded contact) |
| `implausible_values` | V outside 150–280 V, NaN, saturated ADC, current with zero voltage |
| `dropout_stale` | missing or repeated samples |
| `over_limit` | house + EV above configured limit |

Split train / validation / test **by time and by session** (no leakage between splits).

## Phase D — Feature Extraction (single definition)
Per 1 s window: Vrms, Irms_ev, Irms_house, active power P, apparent power S, PF, contactor state.
Per 10 s rolling window: std and (max − min) of Irms_ev, slope of V vs Irms_ev under load.

- Implement once in portable C/C++ used by the firmware, compiled natively for host unit tests.
- Mirror in Python for training, with a **parity test** on identical inputs (documented tolerance).

## Phase E — Deterministic Baseline
Configurable rule-based detector. Some classes are **rules only** — no ML needed: `current_while_off`, `implausible_values`, `dropout_stale`, `over_limit`, absolute overcurrent.

## Phase F — ML

### F1. Anomaly Detector (runs on the ESP32)
Target the pattern-based classes the rules handle poorly: `current_fluctuation`, `voltage_sag_under_load`, early `overcurrent_creep`.

- Train in Python on `normal` only (unsupervised): evaluate K-means distance and a tiny autoencoder. Optionally a small supervised decision tree (emlearn) using the labels.
- Select by: detection rate on held-out anomalies, **false positives on held-out real-derived normal data ≤ 1 alarm per 10 hours**, model ≤ 50 KB flash, ≤ 20 KB RAM.
- Report honestly whether ML beats the baseline per class. Ship the ML detector as a separate component regardless, and keep the baseline running alongside it.
- Fixed seeds; reproducible training script; versioned model.

### F2. Monthly Consumption Forecast (backend, not on the ESP32)
- Train a simple model (e.g. regression on daily kWh with day-of-week / seasonality) on UCI daily totals.
- Given month-to-date household kWh, predict month-end kWh and whether a tier boundary will be crossed, using the existing tariff module.
- Report MAE on a held-out time period. Show results in the app labeled `ESTIMATE` and `TRAINED ON PUBLIC DATA (UCI)`.
- Must accept the project's own REAL data later without code changes.

## Phase G — Export and Firmware Module
- Export the anomaly model + normalization parameters to a C header (no dynamic allocation if possible).
- New isolated firmware module (e.g. `anomaly/`): FreeRTOS task pinned to **core 1**; Wi-Fi and display stay on core 0.
- Input via a `DataSource` interface: `SIM` (replays a test feature or waveform stream stored in flash / generated on device) or `REAL` (live ADC features).
- Output: anomaly score, detected class, rule flags → added to telemetry with label `MODEL: PUBLIC+SYNTHETIC DATA` and, for REAL data, `UNCALIBRATED`.
- Action policy (configurable):
  - Warn after N consecutive anomalous windows (TFT + app).
  - Optional **auto-pause** through the existing safety state machine after M windows — **OFF by default**. Never bypasses existing logic.
- Firmware changes limited to the new module and minimal hooks. Must compile (PlatformIO or Arduino CLI). **Do not flash.**
- Report static memory usage (flash/RAM) before and after. Inference time on real hardware is **not measured** unless actually run — state that.

## Phase H — App
- Anomaly score chart, current class, rule flags, provenance badges.
- Monthly forecast card (predicted month-end kWh, predicted tier, `ESTIMATE` badge).
- Keep the persistent banner **SIMULATION MODE — NO REAL HARDWARE CONTROL** in the Simulator.
- Data sources / credits screen or section citing UCI and ACN-Data.

## Phase I — Calibration and Retraining Procedure
Write a short doc for when sensors work:
1. Calibrate SCT and ZMPT and record calibration constants.
2. Collect 5–10 real normal charging sessions and several weeks of house data in `REAL` mode.
3. Retrain anomaly model and forecast on own data (optionally combined with public data), re-threshold, bump model version.
4. Compare false-positive rate and forecast error: public-data model vs own-data model.

## Phase J — Tests
1. Dataset download script reproducible; checksums and provenance/license metadata present.
2. Missing-value handling and resampling correctness.
3. No train/test leakage (time and session split).
4. Labels, metadata, seed reproducibility.
5. Feature parity C ↔ Python.
6. Each baseline rule (positive and negative cases).
7. ML metrics thresholds reproducible from seed.
8. False-positive rate on long held-out real-derived normal sessions.
9. Forecast MAE on held-out period; tier-crossing prediction uses the existing tariff module.
10. Native firmware unit tests for the module; firmware build passes.
11. Auto-pause is off by default and, when on, goes only through the safety state machine.
12. No physical hardware actions from `SIM`.
13. Regression: existing backend and Flutter suites, static analysis, production build.

## Phase K — Report
Datasets used (with citations and licenses) · transformations · per-class metrics table (baseline vs ML) · forecast MAE · chosen model and why · model size and memory budget · files changed · build/test commands with actual results · limitations.

Mandatory statements:
- Normal behavior is derived from **public datasets measured on other households and chargers** (UCI, Caltech ACN-Data), not from this project's sensors.
- Anomalies are **synthetic**. The model is **not validated against real electrical faults or this project's calibrated sensors**.
- PF accuracy is limited by sequential ADC sampling and uncalibrated sensors.
- The detector is advisory and does not replace hardware protection.

## Execution Rules
- Inspect before modifying; reuse existing ADC/RMS, tariff, and safety code.
- Firmware changes only inside the new module plus minimal hooks; report every hook.
- Never flash the ESP32 or execute physical hardware commands.
- Respect dataset licenses and cite sources.
- No deployment or destructive DB changes without explicit authorization.
- If blocked (dataset access, toolchain, dependencies), finish everything locally testable and report the blocker.
- Implement, test, then report.
