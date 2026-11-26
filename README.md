# SMARTCHARGE — Smart EV Wallbox

An ESP32-based smart EV wallbox prototype that combines RFID authentication, energy monitoring,
Edge AI anomaly detection, a Flutter mobile app, a cloud backend and Digital Twin simulation.

> **Graduation project:** Higher Technological Institute, Department of Communications and Electronics Engineering, academic year 2026–2027.
> **Status:** research prototype. This is **not a certified EVSE**. See [Known Limitations](#18-known-limitations) before connecting anything to mains.

| Component | Version |
|---|---|
| ESP32 firmware | 1.7.0 (`FW_VERSION` in `src/config.h`) |
| Flutter app | 1.7.0+9 |
| Backend | Node.js 22 serverless function + Neon Postgres (deployment #3) |
| Edge AI anomaly model | `anomaly-v2.0.0-egypt-evonly` (K-means, k = 4) |

Every claim in this README comes from the project's own reports. Status tags are used throughout:
**[TESTED-HW]** verified on the prototype · **[IMPLEMENTED]** code exists and passes automated tests, not verified on hardware ·
**[SIMULATED]** Simulator / Digital Twin / Demo Mode · **[SYNTHETIC-DATA]** generated or modeled data · **[PLANNED]** not implemented.

---

## Table of Contents

1. [Project Overview](#1-project-overview)
2. [Problem Statement](#2-problem-statement)
3. [Main Features](#3-main-features)
4. [System Architecture](#4-system-architecture)
5. [Hardware Components](#5-hardware-components)
6. [Electrical Safety Architecture](#6-electrical-safety-architecture)
7. [ESP32 Firmware](#7-esp32-firmware)
8. [RFID Authentication](#8-rfid-authentication)
9. [Energy Monitoring](#9-energy-monitoring)
10. [Edge AI and K-means](#10-edge-ai-and-k-means)
11. [Dataset and Model Evaluation](#11-dataset-and-model-evaluation)
12. [Flutter Application](#12-flutter-application)
13. [Backend Architecture](#13-backend-architecture)
14. [Digital Twin and AI Assistant](#14-digital-twin-and-ai-assistant)
15. [Installation and Setup](#15-installation-and-setup)
16. [Arduino IDE Instructions](#16-arduino-ide-instructions)
17. [Testing and Validation](#17-testing-and-validation)
18. [Known Limitations](#18-known-limitations)
19. [Future Development](#19-future-development)
20. [Repository Layout](#repository-layout)

---

## 1. Project Overview

SMARTCHARGE is a prototype single-phase AC wallbox placed **in front of an existing Mode 2 portable EV charger**.
An ESP32 microcontroller authorizes users with RFID cards and drives, through a transistor and a relay, the coil of a
contactor that switches the charging circuit. Supply voltage and charging current are measured with isolated sensors,
the state is shown on a TFT display, and a bilingual Arabic–English mobile app connects to the wallbox directly over
Wi-Fi or through an online backend. The app estimates the cost of charging under the Egyptian tiered residential tariff
and offers a Simulator, a Digital Twin planner and an AI charging assistant, all isolated from the physical hardware.

## 2. Problem Statement

Home EV charging is often done with a portable Mode 2 charger plugged into a socket. These chargers talk to the vehicle
and include residual-current protection, but they give the household:

- **no control** over who may charge,
- **no measurement** of the energy used,
- **no indication of cost**, which is not obvious under Egypt's tiered tariff (there is a price cliff at 650 kWh/month).

SMARTCHARGE adds access control, metering, cost visibility and supervision around the existing charger.

## 3. Main Features

| Feature | Status |
|---|---|
| RFID card authorization (MFRC522, up to 10 cards in NVS) | [TESTED-HW] 5/5 real cards |
| TFT status display (Boot, Scan, Checking, Granted, Denied, Charging, Grid unavailable, …) | [TESTED-HW] |
| Voltage measurement (ZMPT101B), calibrated to ±1 % | [TESTED-HW] |
| Current / power / energy measurement (SCT-013-100) | [IMPLEMENTED] — current channel **not calibrated** |
| Remote START/STOP over the Internet via the backend | [TESTED-HW] relay only, no load |
| Supervision: over-current, over/under-voltage, grid loss, welded contactor, comm loss | [IMPLEMENTED] host-tested, not HW-tested |
| Edge AI anomaly detection on the ESP32 (rules + K-means + decision tree) | [IMPLEMENTED] advisory only |
| Flutter app (Arabic RTL + English, light/dark, phone/tablet) | [IMPLEMENTED] |
| Egyptian tiered tariff cost tracking (reproduces a real July 2026 bill: 352 kWh → 462.0 EGP) | [IMPLEMENTED] |
| Cloud backend with pairing, commands, telemetry, AI endpoints | [IMPLEMENTED] live deployment |
| Simulator, Digital Twin, AI Charging Assistant, Mission Control, Demo Mode | [SIMULATED] |

## 4. System Architecture

```
                 ┌───────────────────────────── 230 V power path ─────────────────────────────┐
  Mains 230 V ──► MCB 25 A (C) ──► RCCB 30 mA ──► VA-Protector ──► Contactor ──► IEC 60309 ──► Mode 2 charger ──► EV
                                                                     ▲ coil
                 ┌──────────────── Low-voltage control ──────────────┼──────────────┐
                 │  ESP32 GPIO12 ─► BC547 ─► 5 V relay module ───────┘              │
                 │  ZMPT101B (V) ─► GPIO35     SCT-013-100 (I) ─► GPIO34            │
                 │  MFRC522 RFID (VSPI)        2.8" ILI9341 TFT (8-bit parallel)    │
                 └──────────────────────────────────────────────────────────────────┘
                         │ Wi-Fi: WebSocket + REST (local)      │ HTTPS sync (1–15 s)
                         ▼                                      ▼
                  Flutter mobile app ◄────── HTTPS ──────► Backend (Node.js on Neon + Postgres)
                  (Simulator / Twin / Assistant)                  │
                                                                  └─► Gemini (AI assistant, server-side key)
```

## 5. Hardware Components

| Part | Details | Status |
|---|---|---|
| Controller | ESP32-D0WD-V3 dev board (dual core), CP210x USB-UART | [TESTED-HW] |
| Supply | 230 V single-phase, 50 Hz | measured |
| Circuit breaker | bticino FA811C25, 1P, C-curve 25 A | installed |
| Residual-current breaker | A60L, 2P, 63 A, 30 mA | installed |
| Voltage/current protector | OC 22 A, OV 250 V, UV 190 V | installed |
| Contactor | switches the 230 V charging circuit; no auxiliary contact | installed, **never switched a load** |
| Relay | 5 V single-channel module, driven by GPIO12 → 1 kΩ → BC547 | [TESTED-HW] relay clicks |
| RFID | MFRC522 on VSPI | [TESTED-HW] |
| Display | 2.8" ILI9341-compatible TFT shield, 240×320, 8-bit parallel via 74HC245 | [TESTED-HW] |
| Current sensor | SCT-013-100 (100 A / 1 V), one conductor of the EV line, GPIO34 (ADC1) | installed, reads |
| Voltage sensor | ZMPT101B, GPIO35 (ADC1) | [TESTED-HW] |
| Outlet | IEC 60309 socket feeding the Mode 2 charger (16/20 A set by hand) | installed |

**GPIO map** (source of truth: `src/hal/TftPins.h`, `src/config.h`; checked by `test_gpio_map` and compile-time `static_assert`s):

| Function | GPIO |
|---|---|
| TFT RST / CS / RS / WR / RD | 32 / 33 / 15 / 4 / 2 |
| TFT D0–D7 | 21, 13, 26, 25, 17, 16, 27, 14 |
| RFID SS / SCK / MOSI / MISO / RST | 5 / 18 / 23 / 19 / 22 |
| Relay | 12 |
| EV current (ADC1) | 34 |
| Voltage (ADC1) | 35 |
| Spare (house CT, not installed) | 36 |

Analog sensing uses ADC1 because ADC2 is unavailable while Wi-Fi is active.
Details: [`Hardware/`](Hardware) — `GPIO_MAP.md`, `HARDWARE_INTEGRATION.md`, `RFID_MFRC522.md`, `08_Wiring_and_Safety.md`.

## 6. Electrical Safety Architecture

- **Power path:** 230 V → MCB → RCCB → VA-Protector → contactor main contacts → IEC 60309 outlet → Mode 2 charger.
- **Isolation of control:** the relay drives the **contactor coil only**; it never carries charging current. 230 V and low-voltage wiring are kept separate.
- **Sensors are isolated:** current transformer (SCT-013) and voltage transformer module (ZMPT101B).
- **Delivery firmware keeps the relay permanently OFF** (`RELAY_HW_DISABLED=1`, GPIO12 held LOW). The relay can switch only in the
  `DEMO_MODE` build (approved demo, 60 s) or the `MAINS_COMMISSIONED` build, which does not compile without `-DHW_CHECKLIST_SIGNED=1`
  — the signed hardware checklist in [`Hardware/RELAY_CONTACTOR_COMMISSIONING.md`](Hardware/RELAY_CONTACTOR_COMMISSIONING.md). Enforced with
  compile-time `static_assert`/`#error` (host-tested: `test_build_profiles`). [IMPLEMENTED]
- **Coil interlock (fw 1.7.0):** GPIO12 is HIGH only while the relay logic is ON (RFID-authorized START) **and** there is no blocking
  fault, the control loop heartbeat is < 2 s old (also checked by an independent `esp_timer` guard), a valid measurement is < 2 s old,
  the grid was present at turn-on, no simulation/test override is active and the profile's max ON time is not reached. Any drop is
  latched until the controller switches OFF. Relay-live builds contain no simulation hooks. [IMPLEMENTED, host-tested; not HW-tested with the coil]
- **AI is advisory only:** AI-originated commands (`ai-` IDs) may only STOP/PAUSE — enforced by the backend and again by the ESP32.
- **Boot safety:** relay stays OFF across 5× EN reset and 2× power cycle. [TESTED-HW]
- **Software supervision** ([IMPLEMENTED], not HW-tested — no variac or load available):
  over-current > limit + 0.5 A for 2 s; over-voltage > 253 V; grid present ≥ 150 V; current limit 6–25 A (default 20 A);
  under-voltage pause < 195 V for 10 s, resume ≥ 200 V for 30 s (kept above the protector's 190 V trip);
  welded-contactor detection (current > 4.0 A for 5 s while commanded open → latched `CONTACTOR_WELDED`).

Read [`Hardware/08_Wiring_and_Safety.md`](Hardware/08_Wiring_and_Safety.md) before any mains work.

## 7. ESP32 Firmware

Location: [`Firmware/Main/smartcharge_wallbox/`](Firmware/Main/smartcharge_wallbox)

- Arduino-ESP32 core **3.3.12**, FreeRTOS tasks: metering 6 KB (core 0); RFID 4 KB, anomaly 6 KB, cloud 12 KB (core 1).
- Modules (`src/`): `core/` WallboxController state machine, StartGuard, CommLink, WeldedDetector · `metering/` MeasurementEngine, PowerCalculator, ChannelValidity · `hal/` ADC sensors, MFRC522 driver, relay/contactor · `net/` ApiServer (WebSocket + REST), CloudLink (HTTPS), WifiManager, SerialConsole · `ui/` TFT screens · `anomaly/` Edge AI task · `sim/` simulated hardware.
- States: `IDLE`, `AUTH_REQUIRED`, `AUTHENTICATING`, `READY`, `CHARGING`, `PAUSED`, `GRID_OFF`, `FAULT`, `COMPLETED`.
- Build: image 1,383,739 B (70 %) of the 1,966,080 B app partition, static RAM 93,888 B, partition scheme `min_spiffs`, NVS only.
- Measured free stack (B): anomaly 5340/6144, metering 4876/6144, cloud 11696/12288, rfid 3008/4096, loop 5420/8192. [TESTED-HW]
- Build-time switches in `src/config.h`: `HW_SIMULATED`, `RFID_BACKEND`, `METER_BACKEND`, `RELAY_HW_DISABLED`, `DEMO_MODE`, `MAINS_COMMISSIONED` (+ `HW_CHECKLIST_SIGNED`).

Also in this folder:
- [`Firmware/Bringup-Sketches/`](Firmware/Bringup-Sketches) — standalone hardware bring-up sketches (relay, relay click, sensors, TFT pins/probe/test).
- [`Firmware/Host-Unit-Tests/`](Firmware/Host-Unit-Tests) — 12 host test suites (`run_all.sh`), incl. `test_coil_interlock` and `test_build_profiles`.
- [`Firmware/Libraries/`](Firmware/Libraries) — required Arduino library versions.

## 8. RFID Authentication

- MFRC522 reader on its own FreeRTOS task with debounce, health checks and recovery.
- Card directory in NVS, **max 10 cards**, managed from the serial console: `card list | add | del | clear`.
- On `ACCESS_GRANTED` the firmware issues a random `authId` bound to that card. **START is accepted only with that `authId`, once, within 60 s.** `AUTH_REQUIRED` times out after 90 s; "denied" is shown for 4 s.
- The card only authorizes; START comes from the app (local or cloud) carrying the `authId`. **STOP is always accepted** (app, cloud, serial, or the session's own card), even while offline. START/resume/config are rejected while offline.
- "Checking card" takes ≈ 1.2 s (measured 1.21 / 1.22 / 1.22 s). Real-card test: **5/5**. [TESTED-HW]

## 9. Energy Monitoring

- Sampling at **4 kHz** (250 µs), 800-sample windows = 200 ms = 10 mains cycles; a window is discarded if a gap > 10 ms occurs.
- Per window: RMS voltage, RMS current, active power, apparent power, power factor, frequency; energy is accumulated.
- Per-channel plausibility checks: bias midpoint 1.40–1.95 V, clipping < 150 mV / > 3100 mV, 47–53 Hz; `SENSOR_FAULT` after 8 invalid windows (~2 s).
- **Voltage calibration** [TESTED-HW]: factor 840.2; five readings 221.23 / 222.61 / 223.01 / 222.39 / 221.98 V vs 222 V reference → −0.35 … +0.45 %, **5/5 within ±1 %** (reference was the protector display, not a lab True-RMS meter).
- **Current channel: nominal 100 A/V, not calibrated** — no current, power or energy accuracy figure is claimed.
- Noise floors: V 7.71 mV, I 7.43 mV RMS. Idle false current readings at the 1.0 A cut-off: 3.3 % (laptop on charger) and 12.4 % (laptop on battery).
- Guarded calibration console commands (`cal v`, `cal noise`, `cal ct reset`) refuse to calibrate on clipping, a bad midpoint or no signal.

Guides: [`Calibration/`](Calibration).

## 10. Edge AI and K-means

The anomaly detector runs **on the ESP32 as an advisory task**. It has no relay or GPIO access (checked by a static test) and `ANOMALY_AUTO_PAUSE` is `0`.

Pipeline per 1 s frame:

1. **Features:** `rstd_i10` (detrended current std), `slope_vi10` (V–I slope), `vstd10` (voltage std), `itrend60` (current trend, A/min) → signed-log compression → standardization → clip ±20.
2. **Deterministic rules:** current while off, implausible values, dropout/stale data, creep > 21 A, absolute over-current > 22 A.
3. **K-means (k = 4)** distance score against a threshold of **95.93**; alarm after 5 consecutive frames, 12 s warm-up.
4. **Decision tree** (depth 6, 55 nodes) assigns the class: normal / current_fluctuation / voltage_sag_under_load / overcurrent_creep.

Model footprint: 4 features, 4 centroids, 16 parameters, ≈ 0.7 KB flash / 0.9 KB RAM. No neural network or `.tflite` is shipped.
The C firmware matches the Python reference on **2845/2845 frames** (`Edge-AI/Tests/test_parity.py`).

| Path | Content |
|---|---|
| [`Edge-AI/Training/`](Edge-AI/Training) | download → prepare_uci / egypt_load → build_dataset → train_anomaly_egypt → `export_c.py` (generates `AnomalyModel.h`) |
| [`Edge-AI/Model/`](Edge-AI/Model) | `anomaly_model_v1.json`, `anomaly_model_v2.json` (shipped), forecast models and golden vectors |
| [`Edge-AI/Evaluation/`](Edge-AI/Evaluation) | metrics JSON for anomaly and forecast models |
| [`Edge-AI/Tests/`](Edge-AI/Tests) | pytest suite (data, features/rules, models, firmware parity) |
| `Firmware/Main/smartcharge_wallbox/src/anomaly/` | on-device inference (C++) |
| `Flutter-App/smartcharge/lib/edge_ai/`, `lib/forecast/` | app-side Edge AI and forecast |

## 11. Dataset and Model Evaluation

**Data sources** (see [`Datasets/`](Datasets)):

| Folder | Content | Type |
|---|---|---|
| `Real_Public/` | UCI "Individual Household Electric Power Consumption" (France, 2006–2010, CC BY 4.0); Open-Meteo weather archives (Cairo, Paris-Sceaux) | public real data — not this project's sensors |
| `Processed_from_Real/` | cleaned / resampled UCI data | derived from public data |
| `Synthetic/` | `labeled_*`: UCI house load + synthetic EV sessions, noise and injected anomalies · `egypt_*`: modeled Egyptian household load + synthetic EV sessions and anomalies | [SYNTHETIC-DATA] |
| `Real_Bench_Captures/` | raw ADC dumps and soak logs recorded from this prototype's sensors | real, unlabeled, not used for training |

- EV session shapes are a synthetic CC-CV model (Caltech ACN-Data was not used: an API token was not available).
- Anomalies: 7 synthetic injected classes. UCI train split: 120 sessions (80 clean, 40 anomalous), 728,453 one-second frames (202.35 h). Seed 20261027.

**Results — on synthetic anomalies only** (`Edge-AI/Evaluation/anomaly_metrics_v2.json`):

| Class (Egyptian test split, 119 h modeled) | Detected episodes |
|---|---|
| Current fluctuation | 9/11 |
| Voltage sag under load | 11/12 |
| Over-current creep | 8/8 |
| Current while off | 10/10 |
| Implausible values | 12/12 |
| Dropout | 13/14 |

- False alarms per 10 h: **v1 25.55 → v2 0.34** (Egyptian test); v2 **0.00** on the UCI test split.
- Trade-off: v2 lost v1's early creep warning; creep is now caught by the 21 A rule (≈ 0.8 A margin).
- Monthly consumption forecast: the weather model did not beat the baseline on real UCI validation, so the **baseline ships** (2010 test MAE 48.9 kWh).
- The project reports per-class detection and false alarms per 10 h, **not a single "accuracy %"**. The model has **not** been validated on real faults or on this prototype's sensors, and on-device inference time was not measured.

## 12. Flutter Application

Location: [`Flutter-App/smartcharge/`](Flutter-App/smartcharge) — version 1.7.0+9, Android.

- Tabs: **Charging, Twin, Sessions, Cost, Charger, Settings**; plus Simulator, Edge AI, Mission Control, AI Assistant and Demo screens.
- Connects **directly over local Wi-Fi** (WebSocket + REST, protocol v1, 2 Hz telemetry — see `docs/ESP32_PROTOCOL.md`) or **via the cloud backend**.
- No login screen: pairing code (valid 10 min) + hashed app tokens.
- Arabic (default, RTL) and English.
- Egyptian tiered tariff (versioned); reproduces the user's July 2026 bill (352 kWh → 462.0 EGP).
- **Simulator isolation:** every simulated command is rejected by a physical-command gate (`SIM_ORIGIN_REJECTED`); the backend returns 403 for non-REAL origins; an import-graph test enforces the boundary.
- Visual QA: 120 screens (AR/EN × light/dark × phone/tablet), 0 layout errors. Screenshots: `Flutter-App/smartcharge/docs/screenshots/`.

## 13. Backend Architecture

Location: [`Backend/cloud/`](Backend/cloud)

- Node.js 22 serverless function on **Neon**, with **Neon Postgres** (`@neondatabase/serverless`).
- 11 tables (`schema.sql`, `migrations/002_mission_control.sql`): devices, pair_codes, app_tokens, commands, pair_failures, device_profiles, missions, action_proposals, audit_log, telemetry_samples, device_events.
- Device endpoints: `POST /api/device/pair-code`, `/register`, `/sync`.
- App endpoints include `/api/app/pair`, `/state`, `/command`, `/assistant`, `/agent`, `/planner`, `/forecast`, `/bill`, `/simulate`, `/diagnosis`, `/missions`, `/mc/overview`; `GET /api/health`.
- Commands expire after 15 s; duplicate IDs are rejected; unauthenticated routes return 401 (20 app routes covered by `router_audit.test.js`).
- The ESP32 CloudLink syncs every 1–15 s over HTTPS with back-off up to 30 s.
- AI provider keys (Gemini / Anthropic) live **only on the server** as environment variables.

## 14. Digital Twin and AI Assistant

Docs: [`Digital-Twin/`](Digital-Twin)

- **Simulator** — a virtual wallbox in the app; every frame carries `origin: SIM`; there is no path to hardware.
- **Digital Twin** — deterministic session planning and what-if analysis on the virtual wallbox; state of charge is entered by the user. Shared golden vectors keep the app (`lib/twin/`) and backend (`lib/twin.js`) in agreement.
- **AI Charging Assistant** — Gemini via the backend with structured JSON output and strict validation, plus an offline rule-based fallback. Advisory only; it executes actions **only in the Simulator**. Backend live check: agent call HTTP 200 in 2137 ms.
- **Mission Control** — backend agent that explains telemetry and faults (advisory).
- **Demo Mode** — guided tour that runs entirely in simulation.

## 15. Installation and Setup

### Clone

The dataset archives in `Datasets/` (`*.csv.gz`, `*.zip`) are stored with **Git LFS**. Install it before cloning:

```bash
git lfs install
git clone https://github.com/moamenebrahim124-cmyk/SMARTCHARGE-Smart-EV-Wallbox.git
```

### Prerequisites

| Tool | Version used |
|---|---|
| Arduino IDE 2.x or arduino-cli | arduino-cli 1.5.1, esp32 core 3.3.12 |
| Flutter SDK | Dart SDK ^3.13.4 |
| Node.js | 22.x |
| Python | 3.x with `numpy pandas scikit-learn pytest truststore` |

### Backend

```bash
cd Backend/cloud
npm install
cp .env.example .env        # fill in real values locally — never commit .env
npm test                    # unit tests use pg-mem, no database needed
```

Environment variables (`Backend/cloud/.env.example`): `DATABASE_URL`, `REGISTRATION_KEY`, `GEMINI_API_KEY`, `GEMINI_MODEL`,
`AGENT_PROVIDER`, `ANTHROPIC_API_KEY`, `AGENT_MODEL`, `AGENT_ACTIONS_MODE` (keep `simulate`), `AGENT_MAX_RUNS_PER_HOUR`.
Deployment: see `Backend/cloud/README.md` and `Documentation/Guides/18_Backend_Deploy_Final.md`.

### Flutter app

```bash
cd Flutter-App/smartcharge
flutter pub get
flutter test
flutter run --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=<your-backend-url>
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=<your-backend-url>
```

`192.168.4.1` is the wallbox's own access-point address.

### Edge AI

The training scripts expect the original layout `edge_ai/{training,tests,config,models,reports,data/raw,data/processed}`
next to `firmware/smartcharge_wallbox/` (see `Edge-AI/Training/common.py`). To retrain, recreate that layout from this repository:

| Original path | This repository |
|---|---|
| `edge_ai/training/` | `Edge-AI/Training/` |
| `edge_ai/tests/` | `Edge-AI/Tests/` |
| `edge_ai/config/` | `Edge-AI/Config/` |
| `edge_ai/models/` | `Edge-AI/Model/` |
| `edge_ai/reports/` | `Edge-AI/Evaluation/` |
| `edge_ai/data/raw/` | `Datasets/Real_Public/` |
| `edge_ai/data/processed/` | `Datasets/Processed_from_Real/` + `Datasets/Synthetic/` |
| `firmware/smartcharge_wallbox/` | `Firmware/Main/smartcharge_wallbox/` |

```bash
pip install numpy pandas scikit-learn pytest truststore
python training/run_all.py          # download -> ... -> export (fixed seeds)
python -m pytest -q tests           # EDGE_AI_SLOW=1 adds the full-retrain check
```

(`household_power_consumption.txt` is not included: it is the extracted content of `uci_household_power.zip`.)

## 16. Arduino IDE Instructions

1. Install **Arduino IDE 2.x**.
2. *File → Preferences → Additional boards manager URLs*: `https://espressif.github.io/arduino-esp32/package_esp32_index.json`
3. *Tools → Board → Boards Manager*: install **esp32 by Espressif Systems 3.3.12**.
4. *Library Manager*: install the libraries listed in [`Firmware/Libraries/README.md`](Firmware/Libraries/README.md) (ArduinoJson 7.4.3, Async TCP 3.5.0, ESP Async WebServer 3.12.1, LovyanGFX 1.2.31, MFRC522 1.4.12).
5. Open `Firmware/Main/smartcharge_wallbox/smartcharge_wallbox.ino`.
6. *Tools → Board*: **ESP32 Dev Module**. *Tools → Partition Scheme*: **Minimal SPIFFS (1.9MB APP with OTA/190KB SPIFFS)** — required, the image does not fit the default partition.
7. Open `src/config.h` and set `kApPassword` (it is `"<REDACTED>"` in this repository; WPA2 requires at least 8 characters). Review `HW_SIMULATED`, `RFID_SIMULATED`, the meter source and `RELAY_HW_DISABLED` before flashing.
8. Select the COM port (CP210x) and click **Upload**. Serial monitor: 115200 baud.

With arduino-cli:

```bash
cd Firmware/Main
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs smartcharge_wallbox
arduino-cli upload  --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs -p COMx smartcharge_wallbox
```

Flashing notes: [`Documentation/Guides/FLASH.md`](Documentation/Guides/FLASH.md).

## 17. Testing and Validation

| Suite | Result |
|---|---|
| Firmware host tests (12 suites, fw 1.7.0) | **656/656** checks (incl. coil interlock, min ON/OFF, build-profile isolation) |
| Flutter tests (app 1.7.0 + 2026-11-26 changes) | **368 passed**, 2 skipped; `flutter analyze`: no issues |
| Backend `npm test` | **112/112** (incl. `ai_safety.test.js`) |
| Edge AI pytest | **70 passed**, 1 skipped (slow retrain) |
| Real RFID cards | **5/5** [TESTED-HW] |
| Voltage calibration | **5/5** within ±1 % [TESTED-HW] |
| Remote START/STOP over mobile data via backend | relay ON ack 2.3 s, OFF ack 3.6 s [TESTED-HW, no load] |
| Local integration (app + ESP32 + real RFID + real TFT; measurement and contactor simulated), 2026-10-13 | 17/21 passed; 4 failures due to test set-up, not re-run |
| C firmware vs Python anomaly reference | 2845/2845 frames identical |
| Visual QA | 120 screens, 0 layout errors |

Reports: [`Testing/`](Testing) (`10_Test_Report.md`, `19_Compliance_Matrix.md`, `15_Firmware_Audit.md`, flash verification).
Bench scripts used on the hardware: [`Testing/Bench-Tools/`](Testing/Bench-Tools).

## 18. Known Limitations

- The relay → contactor-coil stage (fw 1.7.0 coil interlock, 30 s min ON/OFF, 24 h session limit) is **host-tested and compiled only** — not tested on hardware. Procedure: [`Hardware/HARDWARE_TEST_PROCEDURE.md`](Hardware/HARDWARE_TEST_PROCEDURE.md).
- Load management is implemented but inactive: no house current sensor is fitted.

- The contactor main contacts have **never switched a load**, and **no EV has been charged** through the prototype.
- The **current channel is not calibrated** — no current, power or energy accuracy is claimed.
- Over/under-voltage, over-current, grid-loss and comm-loss behaviour is tested in software and the Simulator only, not on hardware.
- Charging control is **ON/OFF only**; there is no current regulation (charger current is set by hand on the Mode 2 charger).
- No IEC 61851 Control Pilot (CP is handled by the Mode 2 charger); no EV state-of-charge reading.
- No house current sensor, so load management runs on simulated house data only.
- The anomaly model is trained and evaluated on **synthetic anomalies**; it is not validated on real faults or this prototype's sensors.
- The APK was built but not installed on a real phone; screenshots are Flutter test renders. About 60 English strings remain in Arabic mode.
- The tariff table from 2026-08-01 is approximate and not officially verified.
- Contactor auxiliary contact is absent, so contactor state is inferred.

Full list: [`Documentation/Guides/11_Known_Limitations.md`](Documentation/Guides/11_Known_Limitations.md).

## 19. Future Development

- Current calibration with a known resistive load and a clamp meter.
- Contactor switching under load and a real EV session, under a separate safety test plan.
- IEC 61851 Control Pilot (Mode 3) and charger current regulation.
- EV state-of-charge reading (requires CP / vehicle communication).
- House CT for real load management.
- Contactor auxiliary contact for real feedback.
- OTA firmware updates; background push notifications; scheduled charging on the wallbox.
- Retrain the anomaly model on real sessions (e.g. ACN-Data with an API token).

---

## Repository Layout

```
SMARTCHARGE-Smart-EV-Wallbox/
├── Firmware/
│   ├── Main/smartcharge_wallbox/   ESP32 sketch (Arduino IDE / arduino-cli), firmware 1.7.0
│   ├── Bringup-Sketches/           hardware bring-up sketches (relay, sensors, TFT)
│   ├── Host-Unit-Tests/            host-compiled C++ unit tests
│   └── Libraries/                  required Arduino library versions
├── Edge-AI/                        Training/ Model/ Evaluation/ Tests/ Config/ + docs
├── Datasets/                       Real_Public/ Processed_from_Real/ Synthetic/ Real_Bench_Captures/
├── Flutter-App/smartcharge/        Flutter mobile app (lib, test, android, ios, web, docs)
├── Backend/cloud/                  Node.js backend, schema, migrations, tests, .env.example
├── Digital-Twin/                   Digital Twin, Simulator, AI assistant and Mission Control docs
├── Hardware/                       GPIO map, wiring and safety, RFID, hardware integration
├── Calibration/                    sensor calibration guide and report
├── Testing/                        test reports, compliance matrix, bench tools
└── Documentation/                  guides, Edge AI run reports, source package manifest
```

## Security

No credentials are stored in this repository. Real values for `DATABASE_URL`, `REGISTRATION_KEY` and AI provider keys
belong in a local `.env` (ignored by git) or in the hosting provider's environment settings. The dev access-point password
in `Firmware/Main/smartcharge_wallbox/src/config.h` is redacted and must be set before flashing.

## Author

Higher Technological Institute — Department of Communications and Electronics Engineering.
Author: **Moamen Ibrahim**
