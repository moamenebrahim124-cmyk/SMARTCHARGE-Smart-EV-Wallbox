# Run 1 Report — Simulator Upgrade, Hardware Isolation, Digital Twin Integration

Date: 2026-10-26 · Scope: `smartcharge/` (Flutter app) and `cloud/` (backend). Firmware **not modified**, ESP32 **not flashed**, no hardware command sent, nothing deployed.

Backup of everything touched (taken before the first edit): `D:\app\_backup_pre_run1_simulator_20261026\` (`smartcharge/lib`, `smartcharge/test`, `pubspec.yaml`, `cloud/lib`, `cloud/test`, `cloud/api`, `schema.sql`, `index.mjs`).

---

## 1. Summary

| Item | Result |
|---|---|
| Flutter tests | **158 / 158 pass** (baseline 105; +53 new) |
| `flutter analyze` | **No issues** |
| Backend tests (`npm test`) | **67 / 67 pass** (baseline 65; +2 new) |
| Release APK | **Built** — `smartcharge/build/app/outputs/flutter-apk/app-release.apk`, 54.0 MB, SHA-256 `6928F1F9…3C24BD6D` (not installed on a phone) |
| Web build | Built and checked in a browser (phone viewport) — see §8 |
| Firmware | Unchanged (no file newer than the backup) |
| Deployment | **None** (backend change is local only) |

---

## 2. Audit findings (Phase A)

**Original Simulator** (`lib/services/mock/mock_wallbox_service.dart` + `electrical_model.dart`, bottom-sheet panel `screens/simulator/simulator_panel.dart`):
- State machine mirroring the firmware (IDLE, AUTH_REQUIRED, AUTHENTICATING, READY, CHARGING, PAUSED, COMPLETED, FAULT, GRID_OFF), physically consistent P = V·I·PF, energy integration, OU voltage wander.
- Controls: vehicle load (idle/16 A/high), grid fail/restore, sensor/contactor/RFID faults, 8 s Wi-Fi drop, valid/unknown card.
- Missing: time acceleration, house load / load management, voltage override, noise/drift, stale data, presets, month-to-date kWh, session cost, relay requested-vs-actual display, any link to the Digital Twin. Real wall-clock only (`DateTime.now`, `Future.delayed`), so it could not be accelerated or tested deterministically.

**Protocol / data path**: App ↔ ESP32 via `Esp32WallboxService` (WebSocket/HTTP, `cmd`/`ack`), app ↔ cloud relay via `RemoteWallboxService` (`POST /api/app/command`), relay ↔ ESP32 via `/api/device/sync`. The ESP32 is the authority over the relay (GPIO12). Telemetry and commands carried **no origin**.

**Code paths that can reach the relay/contactor** (all end in the ESP32 firmware's `WallboxController`):
1. `Esp32WallboxService._command` → WebSocket/HTTP transport → ESP32.
2. `RemoteWallboxService._request` → cloud `appCommand` → `commands` table → `deviceSync` → ESP32.
3. Both are reached from `WallboxController` (app state layer), which received the concrete service from the DI root `core/di/app_scope.dart`.

**Isolation before this run**: the simulator was a separate class chosen by connection mode — isolated only by *which object was attached*. There was no origin on commands, no rejection on the physical path, and the simulator panel imported the DI root (which imports the physical services).

**Digital Twin**: `lib/twin/twin_engine.dart` (Dart port of `cloud/lib/twin.js`, golden vectors shared with the backend) plans slot-based strategies; Twin Lab reads the controller. Its tariff is FLAT/TOU (marginal rate only).

**Tariff**: `lib/models/tariff.dart` — Egyptian 7-bracket rule (protected 1–2, progressive 3–5 from 0 kWh, flat 6–7), defaults 0.68/0.98/1.15/1.73/2.14/2.41/2.74 EGP/kWh (EgyptERA Aug 2026, verified in an earlier run against 8 published sample bills).

**Load management**: exists **only in firmware** (`src/core/LoadManager.h`): OK→PAUSED after 5 valid windows over the limit; PAUSED→OK after house < limit − 16 A − 4 A held 60 s; UNAVAILABLE after 8 invalid windows; automatic resume ≥ 120 s after the last relay switch. The app had none.

**Settings / navigation**: `AppSettings` (SharedPreferences), tabs Charging/Twin/Sessions/Cost/Charger/Settings, simulator opened from the dashboard flask icon. All preserved.

---

## 3. What was added / changed

### Phase B — Isolation boundary
- `lib/domain/data_source.dart`: `DataSource { SIM, REAL }` and `DataLabel { LIVE, SIMULATED, UNCALIBRATED, STALE, OFFLINE }`.
- `WallboxTelemetry.origin` (SIM from the virtual wallbox, REAL from the ESP32 codec — explicitly set even when the firmware's meter is `SIMULATED`, because the frame still comes from real hardware).
- `CommandRequest(command, origin, authId, config)` — every command carries its origin.
- `PhysicalCommandPort` (interface) implemented by `Esp32WallboxService` and `RemoteWallboxService`. **All** their command methods go through `execute()`, which calls `PhysicalCommandGate.check()` first: a SIM-origin command returns `SIM_ORIGIN_REJECTED`, is logged (`[cmd] REJECTED <CMD> origin=SIM path=…`, kept in `PhysicalCommandGate.rejections`) and **nothing is sent** to the transport.
- `WallboxController` stamps every command with `commandOrigin` (SIM in simulator mode, REAL otherwise) and routes it through `execute()` when the service is physical — so even a mis-attached physical service in simulator mode rejects everything.
- Cloud relay (`cloud/lib/core.js`, `appCommand`): body `origin` other than `REAL` → **403 `SIM_ORIGIN_REJECTED`**, logged, never queued for the device. Missing origin = REAL (older app versions keep working). The app now sends `origin: "REAL"`.
- **Structural** isolation: the simulator lives in its own package `lib/simulator/`, which may import only `models/`, `domain/`, the `WallboxService` interface and the session recorder. The Simulator screen receives only a `VirtualWallboxControl` object and does not import the DI root. Enforced by an import-graph test (§6, test 8).
- In simulator mode the composition root now creates `VirtualWallboxService` (the old `MockWallboxService` is no longer wired into the app; the file and its tests are kept unchanged for now — see §9).

### Phase C — Virtual wallbox (`lib/simulator/`)
- `virtual_wallbox.dart` — deterministic engine:
  - Own sim clock; `advance(real)` × speed **1× / 10× / 60×**; physics integrated in fixed **250 ms windows** (the firmware's measurement window), so results don't depend on UI tick rate or speed.
  - States mapped onto the existing model (`ChargingStatus`): IDLE, AUTH_REQUIRED + AUTHENTICATING (= RFID_AUTHENTICATION), READY, CHARGING, PAUSED, COMPLETED, FAULT, GRID_OFF. **OFFLINE** is a link condition (`SimLinkMode.lost` → `LinkPhase.unreachable`, label OFFLINE), as in the real system — not a charging state.
  - Mirrors firmware rules: START only from READY with the single-use `authId`; preconditions (grid, sensor faults, blocking faults, load management UNAVAILABLE/PAUSED → `HOUSE_CT_UNAVAILABLE`/`HOUSE_LOAD_HIGH`); voltage window 207–253 V debounced 5 windows; software overcurrent (limit + 0.5 A for > 2 s); no-load completion (< 0.5 A for 20 s); blocking faults trip; grid loss ends the session without auto-resume; comm loss keeps charging (current firmware policy).
  - Load management: `lib/domain/load_manager.dart`, a Dart port of `LoadManager.h` (same defaults: 40 A limit, 5 pause windows, 60 s resume hold, 120 s min switch, 8 invalid windows). House main CT = house + EV, as in firmware.
  - Telemetry (all `SIMULATED`): voltage (source − (house + EV)·0.09 Ω), EV current, house base and house-main current, `P = V × I × PF`, energy (integral of measured P), session duration, month-to-date household kWh, session cost. House load profiles (quiet / typical day / strong evening peak) + spikes.
  - The vehicle stops drawing when its **true** energy reaches the target (entered capacity/SoC or energy target); the meter can over/under-read with drift/noise.
  - Charger setting 16 A / 20 A / custom 6–20 A is presented as the **portable charger's manual setting**; the event log says “not a wallbox command”.
  - Scenario controls: quick start, request card / valid / unknown card, start, pause, resume, stop, charger setting, voltage override (180–260 V), sensor noise (0–10 %) and drift (±5 %/h), link loss, stale telemetry, restore, house spike (over-limit), abnormal transitions (START without card, RESUME when not paused, 24 A overcurrent spike, contactor feedback fault, current-sensor fault), RFID fault, grid fail/recover, clear faults, time acceleration, reset.
  - Presets (`sim_config.dart`): Normal 16 A · Normal 20 A · Low evening voltage (~195 V, 1.5 V/min sag) · House peak load triggers pause · Telemetry loss · Stale data · Noisy sensors. Each auto-starts a session at 60×.
  - RFID/START timers run on **real** time so a person can complete the card flow at 60×.
- `virtual_wallbox_service.dart` — adapter implementing `WallboxService`, `SimulationControl`, `VirtualWallboxControl`; frames at ~2 Hz, none while stale/offline; all commands SIM-origin; it is **not** a `PhysicalCommandPort`. The engine refuses REAL-origin commands.
- Simulator screen redesigned (`screens/simulator/simulator_screen.dart`, full page instead of bottom sheet): status + sim clock + speed, **three relay values** — *Requested (virtual)*, *Simulated contactor*, *Physical state* (“unknown — not controlled by Simulator”; the simulator is never attached together with a physical wallbox, so it never claims a physical state), telemetry with labels, presets, all controls, Twin comparison, event log.
- Banner **SIMULATION MODE — NO REAL HARDWARE CONTROL**: on every tab of the app shell, the welcome screen and the Simulator screen whenever connection mode = Simulator.
- Labels: the app's “UNVERIFIED” provenance is now displayed as **UNCALIBRATED** (backend wire value unchanged).

### Tariff rule (configurable, existing rule kept as default)
- `TierRule { EGYPT_BANDS (default, unchanged), MARGINAL, WHOLE_AT_REACHED }` on `ElectricityTariff`, persisted in the tariff JSON (old saved tariffs load as EGYPT_BANDS). Selector added to Settings → Electricity tariff.
- `sessionCost(monthToDateKwh, sessionKwh) = bill(H + E) − bill(H)` — no time-of-day input exists, so start time cannot change cost.
- **Not changed:** the default rates. The run spec lists 0.68 / 0.8736 / 1.064 / 1.736 / 2.184 / 2.352 / 2.89; the existing app uses 0.68 / 0.98 / 1.15 / 1.73 / 2.14 / 2.41 / 2.74 (EgyptERA Aug 2026, previously checked against the regulator's sample bills). The spec says to verify before use and to keep it configurable, so I did not overwrite them — **your decision** (see §10).

### Phase D — Digital Twin integration
- **Shared deterministic math**: `lib/domain/charging_math.dart` (P = V·I·PF, energy, duration, AC↔battery efficiency, session cost, tiers crossed, approximate taper) + `ChargingAssumptions` (PF 0.98, efficiency 0.90, optional taper — always listed to the user). Used by the simulator, the Twin forecast and the comparison layer; no widget computes these.
- **Digital Twin = prediction**: `lib/twin/session_forecast.dart` — inputs (charger setting, nominal voltage, assumptions, target energy, start time, month-to-date kWh, tariff) → expected power, energy, duration, completion time, cost, trajectory. Nominal conditions only. Cross-checked against the existing `twin_engine.simulatePlan(NOW)` (same charging minutes). `twin_engine.dart` itself is untouched (golden vectors with the backend still pass).
- **Simulator = telemetry generator** (above). It never calls the Twin.
- **Comparison layer**: `lib/comparison/twin_sim_comparison.dart` reads a plain-data `SimSessionSummary` (declared inputs + outcomes + event log), builds the Twin input from it, runs the forecast and compares power, energy, duration, completion time and cost — on full sessions when the target was reached, otherwise at the same elapsed time. Deviations are explained from the event log, e.g.:
  - `+26 min: paused by house load limit (1×, first at +20 min)`
  - `−5.3 % power: voltage sag (avg 218 V, min 207 V vs 230 V nominal)`
  - `−12.51 kWh vs the full session: ended early at +14 min (FAULT — Supply voltage 207 V outside 207–253 V (firmware limit).)`
  - `+3.7 % measured energy: current-sensor drift 2.0 %/h (meter reading; the vehicle received the target energy)`
  - `5.0 min without connection: no telemetry, energy unaffected (the wallbox keeps charging on link loss — current firmware policy)`
- UI: comparison card in the Simulator screen and a **Sim** section in the Twin tab (shown only while the simulator is attached).
- Dependency direction: `simulator ↛ twin`, `twin ↛ simulator`, `comparison → both` (enforced by test).

Preset outcomes (5 h at sim time, from the test engine, deterministic seed 7):

| Preset | Twin vs Sim — key result |
|---|---|
| Normal 16 A | power −0.9 %, duration +0.9 % (supply-impedance sag 228 V), energy/cost 0.0 % |
| Normal 20 A | power −1.1 %, duration +1.1 % |
| Low evening voltage | FAULT at +14 min (V < 207 V firmware limit); power −5.5 % before the trip |
| House peak | duration +12.5 % = +26 min LM pause + 1.7 min slower charging |
| Telemetry loss / Stale data | energy identical to Normal 16 A; gap explained as data-only |
| Noisy sensors | measured energy/cost +3.7 % from 2 %/h drift; delivered energy = target |

### Interfaces for Run 2 / Run 3
- `VirtualWallboxControl.snapshot / summary() / simEvents` and `SimSessionSummary` are plain data an AI assistant can read.
- `compareTwinAndSim()` returns structured metrics + explanations (no UI strings to parse).
- `DataSource` / `DataLabel` on every frame lets anomaly detection exclude SIM data from training/alerts.

---

## 4. Files changed

New (app): `lib/domain/data_source.dart`, `lib/domain/charging_math.dart`, `lib/domain/load_manager.dart`, `lib/simulator/sim_config.dart`, `lib/simulator/sim_event.dart`, `lib/simulator/virtual_wallbox.dart`, `lib/simulator/virtual_wallbox_service.dart`, `lib/services/physical/command_gate.dart`, `lib/twin/session_forecast.dart`, `lib/comparison/twin_sim_comparison.dart`, `lib/comparison/comparison_view.dart`, `lib/screens/simulator/simulator_screen.dart`, `lib/screens/simulator/simulation_banner.dart`.

Modified (app): `core/di/app_scope.dart` (simulator mode → `VirtualWallboxService`), `models/models.dart`, `models/tariff.dart` (TierRule, sessionCost), `models/wallbox_command.dart` (CommandRequest; HOUSE_LOAD_HIGH, HOUSE_CT_UNAVAILABLE, SIM_ORIGIN_REJECTED), `models/wallbox_telemetry.dart` (origin), `services/wallbox_service.dart` (PhysicalCommandPort), `services/esp32/esp32_wallbox_service.dart` + `services/cloud/remote_wallbox_service.dart` (gate), `services/esp32/esp32_codec.dart` (origin REAL), `state/wallbox_controller.dart` (origin stamping), `state/charging_insights.dart` (UNCALIBRATED label), `screens/simulator/simulator_panel.dart` (now opens the new screen), `screens/shell/app_shell.dart` + `screens/welcome/welcome_screen.dart` (banner), `screens/twin/twin_screen.dart` (Sim section), `screens/settings/tariff_screen.dart` (rule selector), `widgets/common/status_presentation.dart`, `widgets/common/data_badge.dart`.

New tests (app): `test/virtual_wallbox_test.dart`, `test/tier_rule_and_load_manager_test.dart`, `test/twin_sim_comparison_test.dart`, `test/sim_isolation_test.dart`, `test/simulator_screen_test.dart`.

Backend: `cloud/lib/core.js` (SIM-origin rejection + injectable `log`), new `cloud/test/sim_origin.test.js`.

Firmware: none.

## 5. Migrations · environment variables
- **Database migrations: none.** The origin check needs no schema change (rejected commands are never stored).
- **Environment variables: none new.**
- **App preferences**: the saved tariff JSON gains an optional `rule` field (absent → Egyptian rule). No other storage changes.

---

## 6. Tests (commands and actual results)

```
cd D:\app\smartcharge
set HOME=%USERPROFILE%
D:\src\flutter\bin\flutter.bat analyze      → No issues found!
D:\src\flutter\bin\flutter.bat test         → 00:24 +158: All tests passed!
cd D:\app\cloud
npm test                                    → tests 67, pass 67, fail 0
```

Coverage of the required test areas:

| # | Area | Tests |
|---|---|---|
| 1 | State transitions (valid + rejected) | card flow with authId binding; stale authId rejected; unknown card; auth expiry; 6 invalid transitions rejected and logged; REAL origin refused by the virtual wallbox; fault trip/clear; overcurrent trip; grid loss |
| 2 | Telemetry consistency | P = V·I·PF on every reading (with/without 3 % noise); energy = ∫P (±0.1 %), 16 A ≈ 3.58 kWh/h; 10 s @ 60× ≡ 600 s @ 1× (bit-identical); 10× clock rate |
| 3 | Start / pause / stop / reset | pause freezes energy and keeps the session; resume; stop → COMPLETED + history; target → no-load → COMPLETED after 20 s; reset |
| 4 | Tariff | default rule unchanged (sample values), legacy JSON → default rule, marginal, whole-at-reached, JSON round trip, session cost across the 200 kWh limit for all three rules, start time does not change cost |
| 5 | Load management | pause within 5 windows; 60 s resume hold; 120 s minimum switch interval; hold restarts on a high reading; START refused (`HOUSE_LOAD_HIGH`); LoadManager unit tests (boot UNAVAILABLE, invalid windows neither count nor reset, 8 invalid → UNAVAILABLE) |
| 6 | Telemetry loss / stale | OFFLINE label + NOT_CONNECTED, charging continues; STALE label; service emits no frames while stale/offline and reports `unreachable` → `connected` |
| 7 | Twin ↔ Simulator | forecast math; agreement with `simulatePlan`; normal session within 2 %; house-peak Δduration = pauses + slower charging (±0.1 min); low voltage → sag + early FAULT; telemetry loss leaves energy identical; noise/drift named; running session compared at elapsed time and pause energy gap explained |
| 8 | **Isolation proof** | import graph: no path from `lib/simulator/**` or the Simulator screen to `services/esp32`, `services/cloud`, `services/physical`, `core/di`; simulator ↛ twin/state/comparison; twin forecast ↛ simulator; domain ↛ services/UI. Behaviour: every `WallboxCommand` with origin SIM → `SIM_ORIGIN_REJECTED`, **0 frames** reach a connected ESP32 transport, all logged; REAL START still sent (positive control); cloud service never POSTs SIM commands and sends `origin: REAL`; controller in simulator mode with a physical service attached → all commands rejected, only read-only GETs sent; every preset and every simulator action → **0 physical frames, 0 gate entries**. Backend: SIM → 403, logged, nothing queued for `/api/device/sync`, not stored; non-REAL origins rejected; REAL and legacy accepted |
| 9 | Regression | all 105 pre-existing Flutter tests and 65 backend tests still pass; analyze clean; release APK and web builds succeed |

## 7. Build status
- `flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1` → built, 54.0 MB (with the final code). Not installed on a device in this run.
- `flutter build web --release` → built (used for the visual check).

## 8. Visual check performed (browser, 375 px phone viewport, web build)
- Welcome screen, dashboard (all tabs) and Simulator screen show the purple banner.
- Normal 16 A preset: CHARGING at 60×, Requested ON / contactor CLOSED / Physical “unknown — not controlled by Simulator”, 227.2 V × 16.00 A × 0.98 = 3562 W displayed.
- House peak preset: load management PAUSED (“House 30.7 A > limit 40 A …”), Requested ON vs simulated contactor OPEN, comparison shows “+12 min: paused by house load limit (1×, first at +20 min)”.
- Not checked visually: the Twin tab “Sim” section (covered only by code/analysis), Android rendering.

## 9. Limitations
- The virtual wallbox mirrors the firmware rules as read from source; it is **not** the firmware. Any future firmware change must be ported by hand (LoadManager port, voltage window, overcurrent, no-load completion).
- Electrical model is simplified: fixed 0.09 Ω supply impedance, fixed PF (assumption), first-order 2 s current ramp, house load profiles are illustrative, taper is approximate.
- Firmware window timing is reproduced with 250 ms windows; real windows are ~250 ms but not exact.
- The controller's own STALE detection works on real time (3.5 s); at 60× a short stale interval (< 3.5 s real) appears STALE in the Simulator screen but may not trigger the app-wide STALE state.
- `MockWallboxService` (old simulator) is no longer used by the app but is kept with its tests to keep the change reversible; it can be deleted once you are happy with the new one.
- While paused, the load-management reason shows the *current* house reading (e.g. “House 30.7 A > limit 40 A”, measured after the EV switched off), not the reading that caused the pause. This copies the firmware's wording (`lmReason_` in `WallboxController.cpp`) and reads oddly in both places; worth rewording in app and firmware together.
- `PhysicalCommandGate` log is in memory (cleared on restart); the cloud log goes to the function's console only.
- Pre-existing, not fixed: `Esp32WallboxService.dispose()` closes its streams while the reconnect loop may still emit (“Cannot add new events after calling close”) — found while writing tests; tests use `disconnect()` instead.
- Backend change is local; the live Neon function still accepts commands without an origin check until redeployed.

## 10. Needs validation / decisions
**On the physical ESP32 (nothing here was performed on hardware):**
1. Real sensors are not calibrated: real data must keep showing UNCALIBRATED; verify the label once a calibration record exists.
2. Load-management thresholds (40 A limit, 16 A + 4 A margin, 60 s / 120 s) against the real house main breaker and house CT on GPIO36.
3. Voltage supervision: the firmware trips below **207 V**, but Egyptian evening voltage of ~195 V is common and the VA-Protector cuts at 190 V. The simulator shows the current firmware would end those sessions with a FAULT. Decide whether the software lower limit should change (firmware change, separate approval).
4. Comm-loss policy (charging continues on link loss) — still the open decision from the handoff; the simulator follows the current policy.
5. Verify that real ESP32 telemetry is labelled REAL/UNCALIBRATED and that commands from the APK reach the box with origin REAL (local and via cloud).

**Your decisions:**
- Tariff default rates (spec values vs current EgyptERA Aug 2026 values) — unchanged for now.
- Deploy the backend origin check (`cloud/lib/core.js`) to the Neon function — not done, needs your authorization.
- Delete the legacy `MockWallboxService` after review.
