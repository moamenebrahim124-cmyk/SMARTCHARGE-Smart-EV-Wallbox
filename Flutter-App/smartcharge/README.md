# SmartCharge — Intelligent EV Charging

Android-first Flutter app for the **Smart EV Wall Box Charger (ESP32)** graduation project:
live energy monitoring, RFID-authorized charging control, session history and wallbox
diagnostics — with a physics-based simulator so the UI can be developed without hardware.

```bash
flutter pub get
flutter run            # starts in Simulator mode
flutter test           # 20 tests: physics, protocol codec, state machine, widgets
```

Switch to the real wallbox in **Settings → Connection → ESP32 · Wi-Fi** (default `192.168.4.1:80`, WebSocket).

## Architecture

```
UI (screens/, widgets/)
   │ listens to
state/  WallboxController ── MeasurementHistory ── AppSettings
   │ talks only to
services/wallbox_service.dart   ◄── the single contract
   ├── mock/   MockWallboxService  (state machine + ElectricalModel)
   └── esp32/  Esp32WallboxService (Esp32Codec + WebSocket / HTTP transport)
core/di/app_scope.dart  ← the only place that knows concrete services
```

| Folder | Contents |
|---|---|
| `core/theme` | Design tokens: `AppPalette` (dark/light), `AppType`, `Space`, `Radii`, `Motion`, `AppTheme` |
| `core/constants/brand.dart` | Brand name/tagline (rebrand here) and `HardwareSpec` (230 V, 25 A MCB, limits) |
| `models/` | Typed domain models: `ElectricalMeasurements`, `ChargingStatus`, `WallboxStatus`, `ChargingSession`, `SystemEvent`, `FaultCode`, commands |
| `services/` | `WallboxService` interface, simulator, ESP32 implementation |
| `state/` | `WallboxController` (discrete state), `ValueNotifier`s for 2 Hz values, chart history |
| `screens/` | splash, welcome, dashboard, charging flows, sessions, charger diagnostics, settings, simulator panel |
| `widgets/` | charging ring, measurement tile, live/session charts, status chips, RFID visual, banners |

**Rebuild efficiency:** the controller notifies only on discrete state changes. Measurements,
the active session and chart data use separate notifiers, so a 2 Hz telemetry frame repaints
just the ring, readouts and chart — not the screen.

## Product rules encoded in the app

- The ESP32 is the authority. Buttons send requests; the UI changes only when the wallbox
  reports the new state. Start requires RFID → wallbox-reported system check → ESP32 validation.
- **Grid vs electronics backup are always shown separately.** On grid loss the app shows
  *GRID POWER LOST · Charging stopped · Electronics backup active* and never implies the EV
  runs on the battery. After restore it shows *Wallbox ready* and does **not** assume charging resumed.
- Unavailable values render as "—", never as 0. Status never relies on color alone
  (● active, ○ standby, ■ stopped, ▲ fault + text).
- No safety/certification claims. The current limit is described honestly as a software cutoff
  (no control pilot → the vehicle's draw cannot be throttled).
- Unsupported features are labelled **Coming soon**.

## Simulator

`ElectricalModel` keeps physical relationships: source voltage drifts slowly (OU process),
terminal voltage sags with load (`V = Vs − I·R`), current ramps with the onboard charger,
PF depends on load, `P = V·I·PF`, energy integrates real elapsed time, frequency ≈ 50 Hz.
The flask icon on the dashboard opens scenarios: vehicle load (idle / 16 A / high),
grid failure & recovery, voltage/current sensor faults, contactor & RFID faults, Wi-Fi drop,
valid/unknown RFID cards.

## ESP32 integration

See [`docs/ESP32_PROTOCOL.md`](docs/ESP32_PROTOCOL.md) — versioned JSON protocol (v1),
telemetry schema, commands/acks, and the behaviour the firmware must guarantee.

## Hardware note

The prompt's sample values (31.2 A / 7.05 kW) exceed the 25 A MCB and contactor in this build.
The app therefore uses a configurable limit of 6–25 A (default 20 A) and the simulator's
normal load is 16 A (≈ 3.6 kW). Adjust `HardwareSpec` if the hardware changes.
