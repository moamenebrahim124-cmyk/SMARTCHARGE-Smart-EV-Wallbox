# Architecture — SmartCharge EV Wallbox

## 1. Hardware
```mermaid
flowchart LR
  subgraph Mains["230 V supply (Egypt LV, 50 Hz)"]
    MCB["MCB C25"] --> RCCB["RCCB 30 mA Type A"] --> VAP["VA-Protector<br/>OC 22 A · OV 250 V · UV 190 V"]
  end
  VAP --> K["Contactor (coil via relay)"] --> OUT["Outlet → portable Mode-2 charger (16/20 A set by hand)"]
  VAP --> ZMPT["ZMPT101B<br/>voltage"]
  OUT -. "EV line" .- CT["SCT-013-100 100A/1V<br/>internal burden, bias 1.65 V<br/>ONLY current sensor"]
  subgraph ESP["ESP32-D0WD-V3 (COM7)"]
    ADC1["ADC1: GPIO35 (V) · GPIO34 (I_ev)<br/>GPIO36 unused — no house CT"]
    RELAY["GPIO12 → BC547 → relay (low-trigger)"]
    SPI["VSPI: MFRC522 RFID (5/18/23/19/22)"]
    PAR["8-bit parallel TFT ILI9341 (32/33/15/4/2, D0–D7 21,13,26,25,17,16,27,14)"]
  end
  ZMPT --> ADC1
  CT --> ADC1
  RELAY --> K
```

## 2. Firmware modules (`firmware/smartcharge_wallbox`)
```mermaid
flowchart TB
  ino["smartcharge_wallbox.ino<br/>setup / loop (core 1), partition guard"] --> WC["core/WallboxController<br/>state machine · START guard (authId) · LM (enforced only with house reading)"]
  ME["metering/MeasurementEngine (task, core 0)<br/>4 kHz · 200 ms windows · PowerCalculator"] --> WC
  WC --> RC["hal/RelayContactor → RelayController (only GPIO12 code)"]
  WC --> UI["ui/DisplayUi (TFT, self-recovery)"]
  WC --> NET["net/ApiServer (WS+REST) · CloudLink (MQTT-less HTTPS sync) · SerialConsole (cal, backup export/import)"]
  ME --> AT["anomaly/AnomalyTask (core 1, advisory)<br/>SIM stream | REAL EV-only frames"]
  AT --> DET["AnomalyDetector: features → rules → K-means(4) → class tree"]
  AT -. "telemetry block, TFT line (no relay access)" .-> NET
  NVS[("NVS 0x9000: cards · wallbox cfg (ct=SCT-013-100) · sensorcal · wifi · cloud")] --- WC
```

## 3. Data flow: Simulator / Twin / AI / Edge AI and the isolation boundary
```mermaid
flowchart LR
  subgraph APP["Flutter app"]
    subgraph SIM["lib/simulator (SIM origin)"]
      VW["VirtualWallbox engine<br/>Egypt/UCI house models · grid presets"] --> VWS["VirtualWallboxService"]
    end
    DEMO["lib/demo DemoScenario"] --> VWS
    ASSIST["lib/assistant (Twin planner, approval button)"] --> VWS
    TWIN["lib/twin SessionForecast"] --> CMP["lib/comparison Twin↔Sim"]
    VWS --> CMP
    EDGE["lib/edge_ai AnomalyFeed (replay / telemetry)"]
    EGY["lib/egypt + models/tariff_versions<br/>bills · cliff · meter readings"]
    CTRL["state/WallboxController (stamps origin)"]
    subgraph PHYS["Physical path"]
      GATE["services/physical PhysicalCommandGate<br/>rejects origin SIM"] --> ESPSVC["services/esp32 (WS/HTTP)"]
      GATE --> CLOUDSVC["services/cloud (HTTPS)"]
    end
    CTRL --> GATE
    CTRL --> VWS
  end
  ESPSVC --> FW["ESP32 firmware"]
  CLOUDSVC --> BE["cloud backend (Neon Function)<br/>403 for origin ≠ REAL"] --> FW
  classDef iso fill:#f3e8ff,stroke:#7a3ff2;
  class SIM,DEMO,ASSIST iso;
```
Isolation is enforced three ways (tests): import graph (no path from `lib/simulator`, `lib/demo`, `lib/assistant`, `lib/edge_ai` to `services/esp32|cloud|physical` or the DI root), runtime gate (every SIM-origin command → `SIM_ORIGIN_REJECTED`, 0 frames sent), backend 403. The ESP32 firmware validates every command with its own state machine (START needs the local RFID `authId`); the anomaly module has no relay/GPIO reference (static test).

## 4. Edge-AI pipeline (`edge_ai/`)
```mermaid
flowchart LR
  UCI["UCI household (public, France)"] --> DS["build_dataset (1 s frames)"]
  OM["Open-Meteo ERA5 Cairo / Paris"] --> EL["egypt_load (MODELED Egyptian household)"] --> DSE["build_dataset_egypt"]
  DS --> TR["train_anomaly_egypt → model v2 (EV-only)"]
  DSE --> TR
  TR --> EXP["export_c → AnomalyModel.h · SimStream · app replay"]
  UCI --> FC["train_forecast_egypt → forecast v2 (baseline + crossing probability)"]
  OM --> FC
  FC --> APPF["app crossing_forecast.dart"]
```

## Run 7 additions (v1.5.0)
- **STOP gate:** `core/CommLink.h` `isSafeStopCommand()` + `remoteCommandAllowed(cmd)`; `WallboxController::remoteGate` lets `STOP_CHARGING` / `POST /api/charging/stop` through in every link state (WebSocket, HTTP, REST, cloud). RFID card and serial were never gated. START / resume / config stay rejected `OFFLINE`.
- **Tariff:** `models/tariff.dart` `egyptPreAug2026` (July-bill table) and `egyptCurrentApprox` (≈, from 2026-08-01); `TariffBook` picks by billed month; fixed charges ≈ 35.6 EGP. Same tables in `edge_ai/training/egypt_tariff.py` and `cloud/lib/tariff.js` (`POST /api/app/bill`, forecast `bill` block).
- **Bill calibration:** `edge_ai/training/bill_calibration.py` → `config/egypt_monthly_kwh_approx.json` + `smartcharge/lib/egypt/approx_monthly_kwh.dart` → `AppSettings.householdKwhFor()` → cost tracker → monthly forecast and the **650 kWh cliff** card (`egypt/cliff.dart` `Cliff650`).
- **Label:** `l10n.dart` `kApproxEn` / `kApproxAr` + `DataBadge` maps every older ESTIMATE/DEFAULT label to "≈ Approx." / "تقريباً".
