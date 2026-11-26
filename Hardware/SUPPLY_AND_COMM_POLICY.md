# Supply-voltage and communication-loss policy (Run 6, user-confirmed 2026-10-27)

Software supervision only. The real protection is the MCB C25, the RCCB 30 mA Type A
and the VA-Protector (OC 22 A / OV 250 V / **UV 190 V**).

## 1. Undervoltage (replaces the former 207 V lower limit)

| Rule | Default | Configurable |
|---|---|---|
| Pause when the supply stays **below** the stop threshold **continuously** | **195 V RMS for 10 s** | stop V (must be **> 190 V**), stop delay 1–120 s |
| Allowed again when the supply stays **at or above** the resume threshold | **≥ 200 V for 30 s** | resume V (> stop V), resume delay 5–1800 s |
| Short dips (< stop delay, or one window ≥ stop V in between) | no effect | — |
| Invalid measurement windows | neither count towards nor reset the stop timer; restart the resume hold | — |

* Undervoltage is **not a fault**: a running session is **PAUSED** (relay OFF, session open),
  START / RESUME are refused with `UNDERVOLTAGE`.
* Resume happens **only** through the controller's single automatic-resume gate
  (`core/AutoResume.h`): all automatic pause causes cleared (undervoltage and load management),
  `preconditions()` pass (grid, faults, load management) and the 120 s minimum relay switch
  interval has elapsed. A user pause is never resumed automatically. No bypass.
* Any configuration with the stop threshold ≤ 190 V is **rejected** (firmware `SET_CONFIG`,
  serial `uv`, backup restore, app settings), so the software pause always comes before the
  VA-Protector cuts the supply.
* Below 150 V the grid is treated as lost (unchanged: the session ends, `GRID_LOST`).
* Overvoltage (> 253 V, debounced, blocking fault `VOLTAGE_OUT_OF_RANGE`) and overcurrent: unchanged.

Storage: NVS namespace `wallbox`, keys `uvStopV` (float V), `uvStopS` (s), `uvResV` (float V),
`uvResS` (s). Invalid stored values fall back to the defaults.
Interfaces: `SET_CONFIG {undervoltageStopV, undervoltageStopS, undervoltageResumeV, undervoltageResumeS}`
(any subset; validated before anything is applied), serial `uv` / `uv <stopV> <stopS> <resumeV> <resumeS>`,
`backup cfg` carries the four values.
Status JSON: `device.config.undervoltage {stopBelowV, stopAfterS, resumeAtV, resumeAfterS, protectorTripV}`,
`power.undervoltage {state OK|UNDERVOLTAGE, phase OK|LOW_PENDING|UNDERVOLTAGE|RECOVERING, pausedByUV, sinceS}`.
TFT: `LOW VOLTAGE <195V - paused`.
Code: `src/core/UndervoltagePolicy.h` (pure C++, host test `test/test_undervoltage`).

## 2. Communication loss

* Losing Wi-Fi, the backend or the app link during a session **never stops it**. The session
  continues locally with every local protection active: state machine, over/undervoltage,
  overcurrent, contactor/measurement supervision, faults, local RFID stop.
* Control paths: the **local app** (WebSocket client, or protocol-v1 HTTP polling in the last 5 s)
  and the **cloud relay** (successful sync). A path counts once it has been up.
  **OFFLINE** = every such path down for **15 s**. A path down for 5 min while no session is
  active is no longer expected (app closed, AP-only use).
  Backend down with the app still on the LAN, or phone away with the cloud up, is **not** offline.
* **STOP is always accepted (Run 7)** — from every source (RFID card, serial console, app over
  WebSocket/HTTP/REST `/api/charging/stop`, cloud), in every link state including OFFLINE and
  RECONNECTED. It only moves the box to a safe state (relay OFF, session ended). Code:
  `isSafeStopCommand()` / `CommLink::remoteCommandAllowed(cmd)`.
* While **OFFLINE** and **RECONNECTED** (until the buffer is synced): every other **remote** mutating
  command — START, RESUME, configuration and other control changes (`SET_CONFIG`, `CLEAR_FAULTS`,
  `PAUSE_CHARGING`, authorization requests) — over WebSocket, HTTP `/api/v1/cmd`, REST control routes
  or the cloud is rejected with `OFFLINE` (logged `[cmd] REJECTED … reason=OFFLINE`); read-only `GET_*` still work.
  The rejection is checked before the duplicate-ID cache, so the ID is not consumed.
  Cloud commands that were queued during the outage and arrive in the first sync after it are rejected (except STOP).
  Local RFID and the serial console are not remote and always work.
* Buffer (RAM, `core/CommLink.h` `OfflineBuffer`): **120 samples × 16 B = 1,920 B**, one per
  15 s (30 min at full resolution; when full, every second sample is dropped and the spacing
  doubles, so the whole outage stays covered). Each sample: time, state, V, I, P, session energy,
  contactor, undervoltage flag. Sessions ended during the outage (IDs, up to 8; the records stay in
  the RAM ring of 12) and events since the outage (RAM ring of 40) are included. Not stored in NVS:
  a power loss reboots the ESP32 and ends the session anyway; NVS wear is avoided.
* Reconnect: `RECONNECTED` (event `LINK_RESTORED`, TFT `RECONNECTED - syncing`, app banner) →
  the buffer is delivered once: cloud sync body `offline {outageS, samples[], sessions[], events[]}`
  (the backend stores the samples at their original time), WebSocket frame `{"type":"sync","offline":{…}}`,
  or the `offline` block of the HTTP `/api/v1/hello` → `ONLINE`, remote commands enabled
  (event "Buffered data synced … Remote commands enabled again.").
* Status JSON: `link {state ONLINE|OFFLINE|RECONNECTED, remoteCommands, sinceS, outages, buffer {samples, capacity, bytes, intervalS, endedSessions}}`.
  Serial: `link`. `[stat] uv=… link=… remoteCmds=… buffer=n/120`.
* App: shows `WALLBOX OFFLINE` (unreachable) / `CONNECTION INTERRUPTED` (STALE, values paused) during the outage
  and `RECONNECTED` while the box syncs.

Code: `src/core/CommLink.h` (pure C++, host test `test/test_comm_link`), `WallboxController::updateLink/remoteGate/markLinkSynced`.

## 3. Task stack watermark

`uxTaskGetStackHighWaterMark` (ESP32: bytes never used since boot) for the tasks `anomaly` (6 KB),
`metering` (6 KB), `cloud` (12 KB), `rfid` (4 KB) and the Arduino loop (8 KB), sampled every 10 s:
`[stat] stackFree anomaly=<free>/<size> …` and `device.stack.<task>.free/size` in the status JSON
(`anomaly.stackFreeBytes` too). Not measured yet — needs the device (Hardware_BringUp.md §7).
