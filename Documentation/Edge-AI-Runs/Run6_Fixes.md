# Run 6 — Pre-Flash Fixes (decisions confirmed by the user)

## Role
Senior Embedded Systems Engineer and Flutter/Backend Developer.

## Prerequisite
Read `D:\app\Edge AI\Final_Readiness_Report.md`, `Run4_Report.md`, `Hardware_BringUp.md`, and `D:\app\handoff.md`. Back up every file you touch to `D:\app\_backup_pre_run6_fixes_<date>\`.

## Decisions (CONFIRMED by the user — implement exactly)

### 1. Undervoltage policy (replaces the 207 V lower limit)
- Stop threshold: **195 V RMS**, configurable.
- Stop only if voltage stays **below 195 V for 10 s continuously** (persistence, configurable). Short dips do not stop charging.
- Resume threshold: **≥ 200 V** (hysteresis), sustained for a configurable time (default 30 s), then resume **only if** the existing state machine and session rules allow it (same path as other auto-resume cases; do not add a new bypass).
- Must stay **above the VA-Protector UV trip (190 V)** — reject any configuration ≤ 190 V.
- Overvoltage and overcurrent logic unchanged.
- Update everywhere it appears: firmware (state machine, config, NVS key, `status` JSON), app (settings, labels, Simulator presets, Twin assumptions), anomaly rules if they use 207 V, docs, Egyptian evening preset (~200–210 V must now charge normally).

### 2. Communication-loss policy
- If Wi-Fi / backend / app link is lost **during a session**: the session **continues locally**. All local protection (state machine, OV/UV/OC, RFID stop, emergency stop) stays active.
- While offline: **reject remote START** and other remote control commands; local RFID stop always works.
- Telemetry and session records are buffered locally (within NVS/RAM limits) and synced on reconnect; report the buffer size.
- On reconnect: show `RECONNECTED`, sync, re-enable remote commands. App shows `OFFLINE` / `STALE` correctly during the outage.
- Document the policy in the firmware docs, user manual, and report.

### 3. Task stack watermark
- Add `uxTaskGetStackHighWaterMark` reporting for the AnomalyTask (and other app tasks if cheap) to the `[stat]` log and `status` JSON.
- Update `Hardware_BringUp.md` §7 so the stack measurement is real, not "to be added".

### 4. Fix `D:\app\handoff.md` (it is the first file agents read)
- EV current sensor: **SCT-013-100 "100A/1V"**, voltage output, **internal burden, no external burden resistor**, GPIO34 with 1.65 V bias.
- **No house current sensor.** GPIO36 unused (spare). Remove house-SCT placement, shopping-list items, and load-management-from-house-CT text; state load management is `SIM`-only / user-estimate in REAL.
- Undervoltage and comm-loss policies above.
- Tariff section: point to the versioned tariff table from Run 4 and mark it "verify with bill" (do not copy outdated numbers).
- Keep everything else; add a "Changes in Run 6" note at the end.

## Tests
- Firmware native tests: 194 V for 9 s → no stop; 194 V for 10 s → stop; recovery at 199 V → no resume; 200 V for 30 s → resume via normal path; config ≤ 190 V rejected.
- Comm-loss: session continues; remote START rejected while offline; local RFID stop works; buffer + sync on reconnect.
- Stack watermark field present in `status` JSON.
- Simulator: Egyptian evening preset (~205 V) charges without stopping; brownout preset (sustained < 195 V) stops before the 190 V protector trip.
- Full regression: firmware native, firmware compile (min_spiffs), Python, backend, Flutter, analyze, release APK.

## Report
`D:\app\Edge AI\Run6_Report.md`: what changed, files, test results, updated `Final_Readiness_Report.md` checklist (move the three decisions from "Needs the user" to "Done in software, needs hardware validation").

## Rules
- Compile only. Never flash, never send hardware commands, never deploy.
- Reuse existing code; minimal changes.
- Implement, test, then report.
