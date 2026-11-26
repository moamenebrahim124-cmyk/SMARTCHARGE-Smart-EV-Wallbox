# SmartCharge Wallbox Protocol — v1

Contract between the Flutter app and the ESP32 firmware. The app implementation lives in
`lib/services/esp32/` (`esp32_codec.dart`, `esp32_wallbox_service.dart`, transports).

**Principle:** the ESP32 is the measurement and control authority. The app displays what the
ESP32 reports and sends *requests*; the firmware validates every request against its own state
before it touches the relay (which drives the contactor coil — never the charging current).

---

## 1. Transport

| | Preferred | Fallback |
|---|---|---|
| Kind | WebSocket (text frames, JSON) | HTTP polling |
| Endpoint | `ws://<host>:80/ws` | `GET /api/v1/hello`, `GET /api/v1/telemetry` (1 Hz), `POST /api/v1/cmd` |
| Push | telemetry pushed at **2 Hz** + events as they happen | app polls |

Default host is the ESP32 soft-AP address `192.168.4.1` (configurable in the app).
Local network only — no cloud.

**Liveness:** the app marks the link *stale* if no telemetry arrives for **3.5 s** and shows
"Connection interrupted"; it reconnects with backoff 1, 2, 4, 8, 15 s. Charging must continue
(or stop) under firmware control regardless of the app.

## 2. Envelope

Every frame is a JSON object:

```json
{ "v": 1, "type": "<telemetry|event|rfid|ack|hello|cmd>", ... }
```

Versioning rules:
- Unknown fields **must be ignored** by both sides (additive changes are non-breaking).
- Unknown `type`s are dropped.
- A breaking change increments `v`.

Units are encoded in field names — `voltageV`, `currentA`, `powerW`, `energyWh`,
`frequencyHz` — so W vs kW can never be confused.

**Null semantics:** omit a measurement (or send `null`) when it is not trustworthy
(sensor fault, no grid, PF at ~0 A). The app shows "—". Never send `0` to mean "unknown".

**Timestamps:** `ts` is Unix time in seconds (or ms). Without NTP (e.g. in AP mode) send `0`;
the app then uses its receive time. Because the ESP32 has no wall clock without NTP, records
also carry **relative ages** that the app uses as fallback: sessions `startAgoS` / `endAgoS` /
`durationS`, profiles `t0AgoS`, events `agoS` (seconds before the frame was sent).

## 3. Wallbox → App

### 3.1 `telemetry` (2 Hz)

One consistent snapshot — status, state and measurements from the same instant.

```json
{
  "v": 1, "type": "telemetry", "seq": 1842, "ts": 1727000000,
  "device": {
    "id": "WB-001", "name": "Garage Wallbox", "fw": "0.9.4", "rssi": -58, "uptimeS": 94380,
    "config": { "currentLimitA": 20, "autoStopWh": 0, "ct": "SCT-013-030" }
  },
  "power":    { "grid": true, "backup": false },
  "charging": { "state": "CHARGING", "contactor": "CLOSED", "rfid": "AUTHENTICATED", "faults": [] },
  "sensors":  { "voltage": "OK", "current": "OK" },
  "measurements": {
    "voltageV": 230.4, "currentA": 15.92, "powerW": 3632.1,
    "energyWh": 2310.4, "frequencyHz": 50.01, "powerFactor": 0.991
  },
  "session": {
    "id": "S-02415", "start": 1726997700, "energyWh": 2310.4,
    "avgPowerW": 3610, "peakPowerW": 3702, "auth": "RFID", "user": "Owner"
  }
}
```

| Field | Values |
|---|---|
| `charging.state` | `IDLE` `AUTH_REQUIRED` `AUTHENTICATING` `READY` `CHARGING` `PAUSED` `GRID_OFF` `FAULT` `COMPLETED` |
| `charging.contactor` | `OPEN` `CLOSED` `FAULT` (commanded ≠ feedback) |
| `charging.rfid` | `READY` `AUTHENTICATED` `DENIED` `ERROR` |
| `charging.faults[]` | `VOLTAGE_SENSOR` `CURRENT_SENSOR` `INVALID_MEASUREMENT` `CONTACTOR` `OVERCURRENT` `VOLTAGE_OUT_OF_RANGE` `FREQUENCY_OUT_OF_RANGE` `RFID_READER` |
| `sensors.voltage` / `sensors.current` | `OK` `INVALID` `ERROR` (+ app-side `UNKNOWN`) — **per channel since fw 1.6.0** (a bad current sensor no longer marks the voltage INVALID). `ERROR` = sustained (debounced) fault, raises `VOLTAGE_SENSOR` / `CURRENT_SENSOR` |
| `sensors.invalidReason` | e.g. `"V FLAT_AT_RAIL; I_car CLIPPING"` (only while a channel is invalid) |
| `sensors.powerValid` | `true` when both channels are valid → `powerW`, `powerFactor`, energy computed; otherwise those are `null` (fw 1.6.0) |
| `sensors.detail.voltage` / `.current` (fw 1.6.0, additive) | `state`: `OK` `NO_AC` `NO_LOAD` (valid) · `STARTING` `NOT_CALIBRATED` `FLAT_SIGNAL` `FLAT_AT_RAIL` (likely disconnected) `MIDPOINT_OUT_OF_RANGE` `CLIPPING` `FREQ_OUT_OF_RANGE` `SENSOR_ERROR` (invalid); `valid`, `fault`; real sensors also `minMv` `maxMv` `meanMv` `acRmsMv` `factor` `cal` (`REFERENCE` `REFERENCE_UNVERIFIED` `NOMINAL` `NONE`; `SIMULATED` in sim builds) `pin`; voltage: `sensor`, `noAcBelowV`; current: `sensor`, `model`, `nominalAPerV`, `noiseCutoffA` |

Per-channel rules (fw 1.6.0, `metering/ChannelValidity.h`): an invalid channel's value is `null`; the other channel keeps its value. `NO_AC` reports `voltageV: 0` (below the no-AC threshold, valid "no supply"); `NO_LOAD` reports `currentA: 0` (below the noise cut-off). A flat voltage at the bias midpoint = `NO_AC`; flat at an ADC rail = `FLAT_AT_RAIL` (fault path). Device offline is expressed by the link (no telemetry), never by zeros.
| `power.grid` | household AC present (derived from the ZMPT101B waveform) |
| `power.backup` | low-voltage electronics running from the backup battery |
| `session` | `null` when no session is open |
| `seq` | monotonic counter (detects dropped frames) |
| `device.source` | `SIMULATED` or `REAL`: where the electrical values come from |
| `device.hw` | per-subsystem source: `{"measurement":"SIMULATED","contactor":"SIMULATED","rfid":"MFRC522"}` (informational) |
| `device.hw.relay` | contactor-coil relay build mode: `DISABLED` (GPIO12 held LOW) · `GPIO12_DEMO` · `GPIO12` (commissioned) |
| `device.hw.relayOutput` / `relayBlock` (fw 1.7.0, additive) | actual coil-driver pin level `ON`/`OFF` (software-reported; no auxiliary contact) and the coil-interlock reason: `NONE` `HW_DISABLED` `LOGIC_OFF` `FAULT` `HEARTBEAT_LOST` `MEASUREMENT_STALE` `NO_GRID` `SIMULATION_ACTIVE` `MAX_ON_TIME` |
| `device.hw.contactor` | `SIMULATED` (default build) or `INFERRED` (relay-live builds: feedback = coil output) |
| `device.hw.voltageSensor` (fw 1.7.0) | `ZMPT101B` · `NOT_INSTALLED` · `SIMULATED`. With `NOT_INSTALLED`: `sensors.voltage = "NOT_INSTALLED"`, `sensors.detail.voltage.state = "NOT_INSTALLED"`, `measurements.voltageV/powerW/energyWh/frequencyHz/powerFactor = null`, `power.grid = null`, `power.gridMeasured = false`, session `energyWh/avgPowerW/peakPowerW = null` |

### 3.2 `event`

```json
{ "v": 1, "type": "event",
  "event": { "id": "E-91", "ts": 1727000100, "kind": "GRID_LOST", "severity": "CRITICAL",
             "msg": "Household grid power lost. EV charging stopped." } }
```

`kind`: `GRID_LOST` `GRID_RESTORED` `CHARGING_STARTED` `CHARGING_STOPPED` `CHARGING_PAUSED`
`SESSION_COMPLETED` `RFID_ACCEPTED` `RFID_DENIED` `FAULT_RAISED` `FAULT_CLEARED` `CONFIG_CHANGED` `INFO`.
`severity`: `INFO` `SUCCESS` `WARNING` `CRITICAL`. `msg` must be user-readable (no raw error codes).

### 3.3 `rfid`

Sent whenever a card is presented at the reader.

```json
{ "v": 1, "type": "rfid", "ts": 1727000200, "result": "ACCEPTED", "user": "Owner", "uid": "•• 4F:2A" }
```

`result`: `ACCEPTED` `DENIED` `READER_ERROR`. Send only a masked UID; the full UID never leaves the ESP32.

### 3.4 `ack`

Reply to every `cmd`, correlated by `id`.

```json
{ "v": 1, "type": "ack", "id": "c-17", "ok": false, "reason": "GRID_UNAVAILABLE" }
{ "v": 1, "type": "ack", "id": "c-18", "ok": true, "data": { "sessions": [ ... ] } }
```

`reason`: `NOT_AUTHORIZED` `GRID_UNAVAILABLE` `SENSOR_FAULT` `ACTIVE_FAULT` `INVALID_STATE`
`BUSY` `UNSUPPORTED` `UNKNOWN` `STALE_AUTHORIZATION` `DUPLICATE` `HOUSE_LOAD_HIGH` `HOUSE_CT_UNAVAILABLE` `UNDERVOLTAGE` `OFFLINE` `MIN_SWITCH_INTERVAL` (fw 1.7.0). The app times out after 5 s.

## 4. App → Wallbox: `cmd`

```json
{ "v": 1, "type": "cmd", "id": "c-17", "cmd": "START_CHARGING", "args": { } }
```

| `cmd` | `args` | Firmware must |
|---|---|---|
| `REQUEST_AUTHORIZATION` | — | enter `AUTH_REQUIRED` (TFT: "Tap card"), 90 s timeout → `IDLE` |
| `CANCEL_AUTHORIZATION` | — | back to `IDLE` |
| `START_CHARGING` | — | require `READY`, grid present, sensors OK, no blocking fault; then close contactor → `CHARGING` |
| `STOP_CHARGING` | — | open contactor, close session (`STOPPED_BY_USER`) → `COMPLETED` |
| `PAUSE_CHARGING` / `RESUME_CHARGING` | — | open / re-close contactor, session stays open |
| `CLEAR_FAULTS` | — | clear latched faults whose cause is gone |
| `SET_CONFIG` | `currentLimitA`, `autoStopWh`, `ct`, `name` (any subset) | persist (NVS), apply |
| `GET_STATUS` / `GET_MEASUREMENTS` | — | reply with a telemetry-shaped `data` |
| `GET_SESSION` | `id` | `data.session` incl. `profile` |
| `GET_SESSIONS` | `limit` | `data.sessions[]` newest first (profile optional) |
| `GET_EVENTS` | `limit` | `data.events[]` newest first |

Session record (in `GET_SESSION(S)`):

```json
{ "id": "S-02414", "start": 1726900000, "end": 1726906120, "energyWh": 7210,
  "avgPowerW": 4241, "peakPowerW": 4402, "auth": "RFID", "user": "Owner",
  "status": "COMPLETED", "avgV": 229.8, "avgA": 18.6, "avgPf": 0.991, "avgHz": 50.0,
  "profile": { "t0": 1726900000, "dtS": 60, "w": [0, 4120, 4390, 4388] } }
```

`status`: `ACTIVE` `COMPLETED` `STOPPED_BY_USER` `AUTO_STOPPED` `GRID_LOSS` `FAULT` `COMM_LOSS`.

## 5. Behaviour the firmware must guarantee

1. **Grid loss** (no voltage waveform): contactor de-energized (the coil loses supply anyway),
   session closed with `GRID_LOSS`, `state = GRID_OFF`, `power.backup = true`.
   The backup battery never feeds the EV outlet.
2. **Grid restored:** `backup = false`, `state = IDLE`. **Never auto-resume**; a new
   authorization is required.
3. **Sensor fault:** open contactor, close session with `FAULT`, report the sensor as `ERROR`,
   omit the affected measurements.
4. **Overcurrent cutoff:** Irms > `currentLimitA` + 0.5 A for > 2 s → open contactor, raise
   `OVERCURRENT` (latched; cleared by `CLEAR_FAULTS`). This is a software cutoff, not a
   certified protective device. Without a control pilot, the EV's draw cannot be throttled.
5. **Session complete:** Irms < 0.5 A for 20 s while `CHARGING` → close session `COMPLETED`.
6. **Auto-stop:** session energy ≥ `autoStopWh` (if > 0) → close session `AUTO_STOPPED`.
7. The app is never required for safe operation; losing the Wi-Fi link never stops a session.
8. **Undervoltage (Run 6):** supply < 195 V for 10 s continuously → `PAUSED` (not a fault), START/RESUME
   rejected with `UNDERVOLTAGE`; ≥ 200 V for 30 s → resumed only via the normal automatic-resume path.
   Configurable via `SET_CONFIG` `undervoltageStopV|undervoltageStopS|undervoltageResumeV|undervoltageResumeS`
   (stop ≤ 190 V rejected). Telemetry: `device.config.undervoltage`, `power.undervoltage`.
9. **Communication loss (Run 6):** session continues locally; while `link.state` is `OFFLINE` or
   `RECONNECTED`, mutating commands are rejected with `OFFLINE` (GET_* allowed) — except
   `STOP_CHARGING` / `POST /api/charging/stop`, which is **always accepted** (Run 7, safe state). On reconnect the
   buffered data is sent once: WebSocket frame `{"v":1,"type":"sync","offline":{outageS, intervalS, dropped,
   samples:[{ageS, ts, state, voltageV, currentA, powerW, energyWh, contactor, undervoltage?}], sessions:[…], events:[…]}}`,
   the `offline` block of `/api/v1/hello`, or the cloud sync body. Telemetry: `link {state, remoteCommands, sinceS,
   outages, buffer{samples, capacity, bytes, intervalS, endedSessions}}`; `device.stack.<task>{free,size}` (bytes).
   Full rules: `firmware/docs/SUPPLY_AND_COMM_POLICY.md`.
10. **Contactor coil (fw 1.7.0):** GPIO12 drives a relay that switches ONLY the contactor coil. The coil is
    energized only while RelayLogic is ON and the coil interlock holds (no blocking fault, loop heartbeat < 2 s,
    valid measurement < 2 s old, grid present at turn-on, no simulation override, profile max ON time); any drop is
    latched until the controller switches OFF. Default builds hold GPIO12 LOW permanently.
    See `firmware/docs/RELAY_CONTACTOR_COMMISSIONING.md`.
12. **Contactor anti-chatter (fw 1.7.0):** no coil ON within 30 s of the last OFF or a reboot — START/RESUME
    are rejected with `MIN_SWITCH_INTERVAL` (the RFID authorization is not consumed); a load-management pause waits until
    the coil has been ON for 30 s. STOP, faults, grid loss, undervoltage and the coil interlock are never delayed.
11. **AI-originated commands (fw 1.7.0):** a command whose `id` starts with `ai-` (an AI proposal approved by
    the user, queued by the backend) may only be `STOP_CHARGING`, `PAUSE_CHARGING` or `GET_*`; anything else is
    rejected with `NOT_AUTHORIZED`.

## 6. Measurement notes (ESP32 side)

- Sample the ZMPT101B and SCT-013 channels **simultaneously** (or with a known, compensated
  skew) at ≥ 2 kHz, over an integer number of mains cycles (e.g. 10 cycles = 200 ms).
- Remove DC bias per window (sensors are biased to mid-rail for the ADC).
- `Vrms = sqrt(mean(v²))`, `Irms = sqrt(mean(i²))`, **`P = mean(v·i)`** (includes phase),
  `S = Vrms·Irms`, `PF = P / S` (report `null` when Irms is near zero).
- Frequency from zero-crossing timing of the voltage waveform, averaged over the window.
- Energy: `E += P · Δt` with the real elapsed time between windows.
- Calibration constants depend on the SCT-013 variant (`ct`): `-000` is a current-output CT and
  needs an external burden resistor; `-015 … -100` have a built-in burden (1 V at rated current).

## 7. Reference implementation and test hooks

The ESP32 firmware in `firmware/smartcharge_wallbox` implements this protocol:
WebSocket `/ws` and the HTTP fallback on port 80. It sends a `hello` frame on
connect (`protocol`, `device`, `capabilities`) followed by telemetry.

Development builds also expose REST endpoints for diagnostics and simulated
hardware events. They are not part of the app contract:
`GET /api/health|status|measurements|session|sessions|events`,
`POST /api/charging/start|stop|pause|resume`, `/api/auth/request`,
`/api/fault/clear`, `/api/rfid/simulate`, `/api/grid/simulate`,
`/api/fault/simulate`, `/api/sim/load`, `/api/sim/offline`.
See `firmware/README.md`.

