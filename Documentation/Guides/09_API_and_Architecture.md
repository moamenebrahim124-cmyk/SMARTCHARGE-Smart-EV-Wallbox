# API & Architecture Overview

Full diagrams of hardware, firmware modules, Simulator/Twin/AI isolation and the Edge-AI pipeline: `Edge AI/Final/Architecture.md` (still accurate). This page adds the 2026-11-17 changes and the contracts.

## System
```mermaid
flowchart LR
  subgraph ESP["ESP32 firmware 1.6.0"]
    ADC["AdcSensors (GPIO35 V, GPIO34 I)"] --> ME["MeasurementEngine + ChannelValidity (per channel)"]
    ME --> WC["WallboxController (state machine, RFID authId, OV/UV/OC, sensor faults)"]
    WC --> RC["RelayController GPIO12 → contactor coil"]
    WC --> API["ApiServer WS/REST · SerialConsole (cal, meter) · CloudLink"]
  end
  API <-->|"ws://…/ws, /api/* (protocol v1)"| APP["Flutter app (local Wi-Fi)"]
  API -->|HTTPS device sync| BE["Backend (Neon Function) + Neon Postgres"]
  APP <-->|HTTPS app API| BE
  APP --> SIM["Simulator / Digital Twin / Assistant (SIM only)"]
```

## Contracts (firmware ↔ backend ↔ app) — per-sensor status
| Field | Firmware (`net/Protocol.cpp`) | Backend (`lib/telemetry.js`) | App (`models/sensor_channel.dart`) |
|---|---|---|---|
| `sensors.voltage/current` | `OK` `INVALID` `ERROR`, per channel | passed through | `SensorStatus.ok/invalid/error/unknown` |
| `sensors.invalidReason` | `"V …; I_car …"` | `invalidReason` | `SensorReport.invalidReason` |
| `sensors.powerValid` | bool | `powerValid` (null for old fw) | `SensorReport.powerValid` |
| `sensors.detail.{voltage,current}.state` | `chv::wire()` 11 states | `CHANNEL_STATES` whitelist, else `UNKNOWN` | `ChannelState` enum, unknown-safe |
| `.cal` | `REFERENCE` `REFERENCE_UNVERIFIED` `NOMINAL` `NONE` (`SIMULATED`) | `CAL_SOURCES` | `CalProvenance` |
| `.model` `.nominalAPerV` `.noiseCutoffA` `.noAcBelowV` | from NVS / config | normalised numbers | shown on Sensor & calibration screen |
| measurements | invalid channel → `null`; power/PF `null` unless both valid | `num()` keeps null | `ElectricalMeasurements` nullable |
Units are in field names (V, A, W, Wh, Hz, mV). Timestamps: `ts` = epoch seconds (device), app falls back to receive time. Spec: `smartcharge/docs/ESP32_PROTOCOL.md`. Backend API: `cloud/README.md`. Compatibility: all additions are additive; older firmware frames still decode (tests on all three sides).

## Database
Neon Postgres (`cloud/schema.sql`, `cloud/migrations/002_mission_control*.sql`). Telemetry is stored as JSON per device, so the per-channel contract needs **no migration**; no database operation was performed in this run.
