# Run 6 Report — Pre-Flash Fixes (decisions confirmed by the user)

Date: 2026-10-28 · **Compile only. Nothing was flashed, no hardware command was sent, nothing was deployed, no database was changed.**
Backup before the first edit: `D:\app\_backup_pre_run6_fixes_20261027\` (371 files: firmware sketch, `sketch.yaml`, `src/`, `test/`, `docs/`, `tools/`, README; app `lib/`, `test/`, `pubspec.*`, `docs/`; backend `lib/`, `test/`, `index.mjs`, `package.json`, `schema.sql`, README; edge_ai training/tests/docs; `docs/`, `handoff.md`; `Edge AI/*.md` + `Final/`).
Prerequisites read: `Final_Readiness_Report.md`, `Run4_Report.md`, `Hardware_BringUp.md`, `handoff.md`.

## 1. Summary
| # | Decision | Result |
|---|---|---|
| 1 | Undervoltage policy (195 V / 10 s pause, ≥ 200 V / 30 s resume, > 190 V enforced) | Implemented in firmware, app Simulator/Twin/settings/banners, docs. Host-tested. Egyptian evening ~205 V charges normally; brownout pauses ~100 s **before** the 190 V protector trip (Simulator). |
| 2 | Communication-loss policy | Session continues locally; remote commands rejected with `OFFLINE`; RAM buffer **120 samples × 16 B = 1,920 B** (30 min at 15 s, decimated beyond) synced on reconnect; `RECONNECTED` on TFT/app; backend stores the synced samples. Host-tested. |
| 3 | Task stack watermark | `uxTaskGetStackHighWaterMark` for anomaly/metering/cloud/rfid/loop tasks in `[stat]` and `device.stack` of the status JSON. Bring-up §7 updated. **Values not measured** (needs the device). |
| 4 | `handoff.md` fixed | Sensor facts, no house CT, both policies, tariff pointer, "Changes in Run 6". |

## 2. What changed

### 2.1 Undervoltage (firmware)
- `src/core/UndervoltagePolicy.h` (new, pure C++): OK → UNDERVOLTAGE when **every** valid window is < `stopBelowV` for `stopAfterMs` (a window ≥ stop V restarts the timer → short dips never stop; invalid windows neither count nor reset). UNDERVOLTAGE → OK after every valid window ≥ `resumeAtV` for `resumeAfterMs` (any lower or invalid window restarts the hold). `validate()` rejects stop ≤ 190 V, resume ≤ stop, thresholds > 230 V, delays outside 1–120 s / 5–1800 s.
- `src/core/AutoResume.h` (new): the **single** automatic-resume gate. The existing load-management resume in `WallboxController` was refactored into `autoResume()`, which now serves both causes: all automatic causes cleared + `preconditions()` + the existing 120 s minimum relay switch interval. User pauses never auto-resume. No new bypass.
- `WallboxController`: the `< 207 V` half of `VOLTAGE_OUT_OF_RANGE` was removed (overvoltage > 253 V unchanged, still a blocking fault). UV → session **PAUSED** (relay OFF, session open, `pausedByUV`), START/RESUME refused with new reason `UNDERVOLTAGE`. Config in `WallboxConfig.uv`, NVS keys `uvStopV`, `uvStopS`, `uvResV`, `uvResS` (invalid stored values → defaults). `setUndervoltage()` validates.
- `config.h`: `kVoltageMinV` removed; `kUvStopBelowV 195`, `kUvStopAfterMs 10000`, `kUvResumeAtV 200`, `kUvResumeAfterMs 30000`. DEMO comment updated.
- Interfaces: `SET_CONFIG` args `undervoltageStopV|StopS|ResumeV|ResumeS` (any subset; **validated before anything is applied** — an invalid value rejects the whole command); serial `uv` / `uv 195 10 200 30`; `backup export`/restore carry the four values (Run 5 backups without them keep defaults). Status JSON: `device.config.undervoltage {…, protectorTripV:190}`, `device.config.overvoltageV`, `power.undervoltage {state, phase OK|LOW_PENDING|UNDERVOLTAGE|RECOVERING, pausedByUV, sinceS}`. TFT: `LOW VOLTAGE <195V - paused`.
- Anomaly rules: no 207 V threshold existed in the anomaly module or the Python training rules (checked); unchanged.

### 2.2 Communication loss (firmware + backend)
- `src/core/CommLink.h` (new, pure C++): control paths = **local app** (WebSocket client, or protocol-v1 HTTP polling in the last 5 s) and **cloud** (successful sync). A path counts once it has been up. **OFFLINE = every expected path down for 15 s** (Wi-Fi loss takes both down). Backend down with the app still on the LAN, or phone away from home with the cloud up, is *not* offline — otherwise a remote STOP via the cloud would be blocked for the whole session. A path down 5 min with no session is no longer expected. States ONLINE → OFFLINE → RECONNECTED → (`markSynced`) ONLINE.
- `OfflineBuffer`: 120 × 16 B samples (time, state, V, I, P, session energy, contactor, UV flag), 15 s spacing, decimation when full; IDs of sessions ended during the outage (≤ 8; records stay in the RAM ring of 12); events since the outage (RAM ring of 40). **RAM, not NVS**: a power loss reboots the ESP32 and ends the session anyway; avoids NVS wear.
- Gate: `WallboxController::remoteGate()` used by `protocol::handleCommand(…, remote=true)` (WebSocket, HTTP `/api/v1/cmd`, cloud) and the REST control routes in `ApiServer`. Mutating commands → `OFFLINE`; `GET_*` allowed; checked **before** the duplicate-ID cache. Serial console passes `remote=false`. RFID `handleScan()` does not use the gate (card stop always works). Cloud commands that were queued during the outage and arrive in the first sync after it are rejected.
- Sync on reconnect: WebSocket frame `{"type":"sync","offline":{…}}` (pushed from `ApiServer::loop`), the `offline` block of `/api/v1/hello` / WS hello, or the cloud sync body (`CloudLink`, fast re-poll while pending; `markLinkSynced` only after HTTP 200, after the commands in that response were handled). Events `LINK_LOST` / `LINK_RESTORED` ("RECONNECTED …", "Buffered data synced … Remote commands enabled again."). TFT: `OFFLINE - charging continues` / `OFFLINE - local only` / `RECONNECTED - syncing`. Status JSON `link {state, remoteCommands, sinceS, outages, buffer{samples, capacity, bytes, intervalS, endedSessions}}`; serial `link`.
- Session continuation itself needed no change (already the behaviour; J2 now by decision).
- Backend (`cloud/lib/core.js`, `mission_control.js`, `index.mjs`): `deviceSync` passes `body.offline` to `onDeviceSync`, which stores up to 120 buffered samples in `telemetry_samples` at `t − ageS` (invalid ages ignored) and a `RECONNECTED` device event. Existing table, **no migration, not deployed**.

### 2.3 Stack watermark (firmware)
`smartcharge_wallbox.ino`: `sampleStacks()` every 10 s (`xTaskGetHandle` + `uxTaskGetStackHighWaterMark`, bytes never used since boot) for `anomaly` 6 KB, `metering` 6 KB, `cloud` 12 KB, `rfid` 4 KB, loop 8 KB. Log `[stat] stackFree anomaly=<free>/6144 …`, `[stat] uv=… link=… remoteCmds=… buffer=n/120`; status JSON `device.stack.<task>{free,size}` and `anomaly.stackFreeBytes`.

### 2.4 App (Flutter)
- `lib/domain/undervoltage_policy.dart` (new): Dart mirror of the firmware policy + validation.
- Virtual wallbox: overvoltage-only fault, UV pause/resume through the same combined auto-resume path, `PauseCause.undervoltage`, `SimEventKind.pausedByUndervoltage`, rejection `UNDERVOLTAGE`; virtual card **stops a session while the link is lost** (local RFID); link-loss/restore messages state the policy ("OFFLINE … remote commands refused", "RECONNECTED: buffered data synced …"). Remote commands while lost were already refused (`NOT_CONNECTED`).
- Presets: `lowEveningVoltage` → ~200 V, charges normally; `egyptSummerEvening` → ~205 V at the box; **new** `egyptUndervoltageDip` (< 195 V for ~6 min → pause, auto-resume); `egyptBrownout` relabelled (pause < 195 V, then 190 V trip).
- Twin: new assumption line (pause below 195 V/10 s would lengthen the session); Twin↔Sim comparison explains undervoltage pauses. Demo caption: "~205 V — charging continues; firmware pauses only below 195 V for 10 s".
- Real wallbox: `WallboxConfig` + codec send the four UV args; telemetry decodes `UndervoltageInfo`, `deviceLink`, `offlineBufferSamples`; **Settings → Undervoltage protection** (shows policy + live phase, edit dialog validated with the same rules; firmware validates again); banners **LOW SUPPLY VOLTAGE** and **RECONNECTED** (Arabic phrases added); rejection texts for `UNDERVOLTAGE` and `OFFLINE`. Existing OFFLINE (unreachable) and STALE ("CONNECTION INTERRUPTED") banners unchanged and still shown during the outage. `HardwareSpec.voltageLow` 207 → 195 (dashboard band), plus `undervoltageResumeV`, `vaProtectorUndervoltageV`. Simulator screen text updated.
- App version unchanged (1.4.0+5).

### 2.5 Docs
`handoff.md` (§3 GPIO rows for 34/35/36, new §3a Sensors, §3b policies, J2 + open decision 1 marked decided, tariff → Run 4 versioned table "VERIFY WITH YOUR BILL" without old numbers, "Changes in Run 6"). Note: the file contained **no** house-SCT placement, shopping-list or house-CT load-management text to remove; explicit statements were added instead. New `firmware/docs/SUPPLY_AND_COMM_POLICY.md` (linked from `firmware/README.md`); `smartcharge/docs/ESP32_PROTOCOL.md` §5 items 8–9; `Hardware_BringUp.md` §3 (new rows: status JSON, `uv`, `uv 190 …` rejected, comm-loss check), §7 (real stack row, UV bench note using `meter test vscale`); `Final/User_Manual_AR.md` §3 items 5–6 (Arabic); `Final/Limitations_and_FutureWork.md`; `Final/CHANGELOG.md`; `Final_Readiness_Report.md` (below).

## 3. Files
**New:** `firmware/smartcharge_wallbox/src/core/{UndervoltagePolicy.h, AutoResume.h, CommLink.h}`, `firmware/test/test_undervoltage/test_undervoltage.cpp`, `firmware/test/test_comm_link/test_comm_link.cpp`, `firmware/docs/SUPPLY_AND_COMM_POLICY.md`, `smartcharge/lib/domain/undervoltage_policy.dart`, `edge_ai/tests/test_run6_firmware.py`, `Edge AI/Run6_Report.md`, logs `edge_ai/reports/{fw_build_run6, native_run6, pytest_run6, cloud_test_run6, flutter_test_run6, apk_build_run6}.log`.
**Modified — firmware:** `smartcharge_wallbox.ino`, `src/config.h`, `src/types.h`, `src/core/WallboxController.{h,cpp}`, `src/net/{Protocol.h, Protocol.cpp, ApiServer.h, ApiServer.cpp, CloudLink.h, CloudLink.cpp, SerialConsole.cpp}`, `src/ui/DisplayUi.{h,cpp}`, `firmware/README.md`.
**Modified — app:** `lib/core/constants/brand.dart`, `lib/models/{wallbox_status, wallbox_command}.dart`, `lib/services/esp32/esp32_codec.dart`, `lib/simulator/{virtual_wallbox, virtual_wallbox_service, sim_config, sim_event}.dart`, `lib/comparison/twin_sim_comparison.dart`, `lib/twin/scenario.dart`, `lib/demo/demo_scenario.dart`, `lib/screens/settings/settings_screen.dart`, `lib/screens/simulator/simulator_screen.dart`, `lib/widgets/banners/system_banners.dart`, `lib/widgets/common/status_presentation.dart`, `lib/l10n/l10n.dart`, `docs/ESP32_PROTOCOL.md`; tests `test/{virtual_wallbox_test, egypt_run4_test, twin_sim_comparison_test}.dart`.
**Modified — backend:** `cloud/lib/{core, mission_control}.js`, `cloud/index.mjs`, `cloud/test/mission_control.test.js`.
**Modified — docs:** `handoff.md`, `Edge AI/{Hardware_BringUp, Final_Readiness_Report}.md`, `Edge AI/Final/{User_Manual_AR, Limitations_and_FutureWork, CHANGELOG}.md`.
DB migrations: none. New env vars: none.

## 4. Tests (commands and actual results)
```
firmware/test (g++, MinGW):
  test_undervoltage   32/32  (NEW)  194 V 9 s → no stop · 194 V 10 s → stop · short dips / invalid windows ·
                                     199 V 2 min → no resume · 200 V 29 s → still UV · 200 V 30 s → allowed ·
                                     205 V / 200 V 10 min → never stops · config 190 V / 185 V rejected, 190.1 V ok,
                                     resume ≤ stop / bad delays rejected · auto-resume gate: needs UV clear +
                                     preconditions + min switch interval, never after a user pause, LM still blocks
  test_comm_link      26/26  (NEW)  < 15 s grace stays ONLINE · Wi-Fi loss → OFFLINE, remote rejected · 10 min
                                     outage with session stays OFFLINE · reconnect → RECONNECTED (still rejected) →
                                     synced → ONLINE · backend-only / phone-away cases stay ONLINE · forget rule ·
                                     buffer 1,920 B, 120 samples / 15 s, decimation to 60 s over 90 min, sessions capped
  test_anomaly 51/51 (SIM stream 2845/2845 identical, 10 warnings) · test_load_manager 20 · test_relay_logic 69 ·
  test_power_calc 7 · test_ct_config 10                                     [edge_ai/reports/native_run6.log]
arduino-cli compile (sketch.yaml → min_spiffs), output firmware/build_run6
  → EXIT 0, 1,373,199 B flash (69 %), 93,768 B static RAM                     [edge_ai/reports/fw_build_run6.log]
  (Run 5: 1,361,083 B / 91,520 B; +12.1 KB flash, +2.2 KB RAM incl. the 1,920 B buffer)
  first attempt failed (gStacks used before its definition in the .ino) → fixed → EXIT 0
cd edge_ai ; python -m pytest -q tests  → 65 passed, 1 skipped (slow full retrain)  [reports/pytest_run6.log]
  incl. NEW test_run6_firmware.py (3): stack field in status JSON, no 207 V constant, UV NVS keys/gate, remote gate
cd cloud ; npm test                      → 84/84 (NEW: offline buffer stored at original time + RECONNECTED event)
cd smartcharge ; flutter analyze         → No issues found!
flutter test                             → +253 ~1: All tests passed! (1 skipped = visual-QA capture tool)
  NEW/changed: low evening ~200 V charges (no fault/pause); dip → pause (no fault, RESUME refused UNDERVOLTAGE) →
  auto-resume via the normal path; < 10 s dip no pause; link lost: charging continues, remote STOP/START refused,
  virtual card stops, RECONNECTED logged; Egyptian summer evening ~205 V charges, no fault; brownout: UV pause
  (20:08:36) before the VA-Protector trip (20:10:15); Twin↔Sim explains the UV pause; low-voltage comparison no
  longer "ended early / FAULT". Changed expectations (reason: the decision replaces the 207 V trip): the old
  "lowEveningVoltage ends with FAULT" tests (virtual wallbox, Twin↔Sim) and the summer-evening range 205–212 → 200–210 V.
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1
  → 57.2 MB, sha256 cf94d38f2de7a211ac3c713543a25655b6b108b770a38bd55c261245aecaf66c   [reports/apk_build_run6.log]
  (smartcharge/build/app/outputs/flutter-apk/app-release.apk; NOT installed; Final/SmartCharge-1.4.0.apk left unchanged)
```
No test was skipped to make a suite pass and no assertion was weakened beyond the decision-driven changes listed.
Two of my own new Dart tests failed at first and were corrected (not the code): the short-dip test used 185 V, which correctly trips the simulated 190 V VA-Protector (now 193 V); the brownout test compared `DateTime` with `lessThan` (now `isBefore`).
"Stack watermark field present in status JSON" is verified **statically** (source check + successful compile), not by running the device.

## 5. Updated readiness checklist (`Final_Readiness_Report.md`)
Moved from **Needs the user → Done in software, needs hardware validation**:
| Item | Hardware validation still needed |
|---|---|
| Undervoltage policy (replaces 207 V) | `meter test vscale 0.84` bench check during a relay-disabled session; supervised variac test; real evening sessions |
| Comm-loss policy | Wi-Fi off > 15 s / on during a session (Bring-up §3) |
| Task stack watermark | read `[stat] stackFree` / `device.stack` after a full SIM pass (Bring-up §7) |
Still **Needs the user**: DEMO-mode contactor test approval (not part of the confirmed Run 6 decisions), tariff table confirmation with a bill, bills/meter readings, ACN token, deployment approval, flashing, phone check.

## 6. Notes and limitations
- Remote **STOP** is also rejected while OFFLINE/RECONNECTED, as specified ("reject remote START and other remote control commands"); the RFID card stop at the box is the stop path then. A remote command that cannot reach the box is impossible anyway; the gate matters for commands delivered right after reconnect (e.g. cloud commands queued during the outage) and for channels racing the sync.
- RECONNECTED waits for a consumer of the buffer (app WebSocket/HTTP hello or cloud sync). If the outage ended only because a path was "forgotten" (no session, 5 min), the box stays RECONNECTED until the next app/cloud contact, which syncs it at once.
- The buffer is RAM-only (lost on reboot; a reboot ends the session anyway). Events beyond the 40-entry ring and sessions beyond the 12-entry ring are not kept.
- Undervoltage resume also needs the existing 120 s minimum relay switch interval since the pause (by design: same path as load management), so the effective resume is ≥ 120 s after the pause even though the voltage hold is 30 s.
- Nothing in this run is measured on hardware.
