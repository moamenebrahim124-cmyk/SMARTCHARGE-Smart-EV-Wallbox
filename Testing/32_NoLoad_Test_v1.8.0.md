# SMARTCHARGE v1.8.0 — flash + no-load test record (2026-11-28)

Only real serial output and the owner's reported observations. Nothing inferred.

## Flash
| Field | Value |
|---|---|
| 1st flash 20:49 | app sha256 7c0d1499…5420 — RFID reader failed its self-check (software bug, see below) |
| 2nd flash 20:55 | app sha256 6b4a2d63a53efd5a4b1bb850d4716e6e99476d6b1bcfacbef37f312a0ff1dd7d, 0x10000 only, "Hash of data verified" |
| Board / port | ESP32-D0WD-V3 rev 3.1, 4 MB, COM7 |
| Profile | DEMO_MODE=1 RELAY_HW_DISABLED=0 (no-load contactor test), CT_NOISE_FILTER=1 |

## Bug found on hardware and fixed (1st flash)
`[rfid] ERROR: MFRC522 not detected (VersionReg=0x18, register read-back failed)`.
Cause: since 1.7.4 initChip() switches the antenna OFF before commsOk(), and commsOk() required TxControlReg antenna bits ON
-> every init failed. Fix: the antenna-driver check runs in initChip() before AntennaOff; health checks verify only the SPI register read-back.
After the 2nd flash: `[rfid] RC522-compatible clone detected … VersionReg=0x18, self-check OK`; `rfid diag`: SPI link OK, write/read-back 0x5A/0xA5/0x3C OK.
Also: `rfid diag` was blocked in relay-live builds (grouped with simulation commands) — moved above that gate (read-only).

## Steps
| # | Step | Result | Source |
|---|---|---|---|
| 1 | Mains OFF, continuity | A2–3 0 Ω; A1–A2 1.92 on 2 k range (~1.92 kΩ); 1–3 open; COM–1 0 Ω | owner |
| 2 | Boot, mains OFF | serial: `GPIO12 driven LOW at 80 ms after boot`, `coil out=OFF block=LOGIC_OFF guardTrips=0`, `gpio12=0`, V=0.0. TFT: header SMARTCHARGE v1.8.0, "No AC" shown; relay LED off | serial + owner |
| 3 | Mains ON (MCB, RCCB, VA-Protector) | owner: no click, relay LED off, TFT "scan RFID". serial 21:00:04 GRID_RESTORED, V 226.4–226.8 V, f 49.98–50.04 Hz, coil out=OFF, gpio12=0, guardTrips=0 | owner + serial |
| 4 | EN reset ×2 with mains ON | owner: no click during both resets, relay LED stayed off. serial 21:01:03 and 21:01:30: `RESET reason 1` (EN reports power-on), `GPIO12 driven LOW at 80/81 ms`, coil out=OFF, guardTrips=0 | owner + serial |
| 5 | 5 V at relay module VCC–GND, relay OFF | owner: 4.9 V (≥ 4.75 V: PASS) | owner |
| 6 (1st try) | Card tap | serial 21:03:42 `RFID_ACCEPTED: Card verified (Owner)`, screen ACCESS_GRANTED, state READY, relay=OFF gpio12=0 — **coil did NOT switch ON**: in this firmware the card only authorizes; START came from the app. Not the owner's spec (tap -> relay ON). Fixed in the next build (DEMO_MODE: card tap calls startCharging()). | serial |
| 7 (1st try) | 5 V while relay ON | owner measured 4.8 V — **but the relay was OFF at that time** (READY state), so this is an idle reading, not a reading under relay load | owner + serial |
| — | 3rd flash 21:11 (card-tap START), app sha256 30c10d93…20e8 | boot: GPIO12 LOW at 81 ms, RFID self-check OK; CT gate boot capture (USB connected): noise 0.55 A, deadband 2.11 A, current BELOW NOISE FLOOR. Mains was off at boot, owner switched it back on: 21:12:26 GRID_RESTORED, 228.0 V 49.97 Hz | serial + owner |
| 6 | Card tap -> contactor ON | owner: click heard, relay LED on, TFT "CONTACTOR ON". serial 21:13:27.036 card detected, 21:13:28.240 `COIL ON GPIO12=HIGH (START)` (1.2 s = card verification delay), gpio12=1, coil out=ON, guardTrips=0, V 227.1 V | owner + serial |
| 7 | 5 V at relay module with relay ON | owner: 4.8 V (≥ 4.75 V: PASS), measured during the ON period 21:13:28–21:13:48 | owner |
| — | Unexpected release | 21:13:48.248 `COIL OFF … LOGIC_OFF`, event "Vehicle finished charging": the existing no-current session end (I < 0.5 A for 20 s) — always true with outputs empty. Disabled for the no-load build in the next flash (card stop + 60 s auto-stop remain). | serial |
| — | Release at 21:13:48 (no-current rule) | owner: release click heard, relay LED off — matches serial COIL OFF 21:13:48.248 | owner + serial |
| — | 4th flash 21:18 (no-current stop disabled), app sha256 f052e4ab6ab4b3a650833316f53392bd92bbd6a674ed223779dde8315d64ff66 | boot with mains ON: GPIO12 LOW at 81 ms, coil OFF, RFID OK; 215.8–218.1 V, 50 Hz; CT gate boot capture (USB): noise 0.98 A, deadband 3.40 A | serial |
| 8 | Tap ON, wait ~10 s, tap same card OFF | owner: click on, stayed on 10 s, second tap released, LED off. serial: 21:19:49.644 COIL ON (START); held 14.8 s; 21:20:04.466 COIL OFF "Charging stopped by card (Owner)"; guardTrips=0 | owner + serial |
| — | Extra taps | serial: card ..19:90 (7-byte UID) DENIED ×3 (not enrolled — correct). Owner tap 21:20:31 accepted but START refused "minimum OFF time, 4 s left" (correct, safe); the retap at 21:20:34 was ignored in READY (usability gap: wait for the 60 s grant expiry) | serial |
| 9 (1st try) | Tap ON + `selftest sensorfault` 5 s later | **Not timed.** 21:22:04.155 COIL ON and, in the same ms, the same card was read again (still on the reader after the 1.2 s verification) and counted as the stop tap -> COIL OFF. Self-test at 21:22:09.596 found the coil OFF. Measured anyway: fault raised 21:22:10.676 (1.08 s after injection), both faults auto-cleared 1.1 s after the injection ended, guardTrips=0. Fix: 3 s card-stop hold-off after START; READY retap retries START (no-load build). | serial |
| — | Owner observation of the 21:22:04 double-read | owner: "a very short click" (the coil output was HIGH for < 1 ms per the serial timestamps; which part clicked, relay or contactor, not determined) | owner + serial |
| — | 5th flash 21:32 (3 s card-stop hold-off, READY retap retry), app sha256 0a8fe474d99555a0149f20f6601d6b09226d32224b2a96fff6018713cf86a8cd | boot: GPIO12 LOW at 80 ms, RFID OK, 217–218 V; CT gate boot capture (USB): noise 0.53 A, deadband 2.03 A | serial |
| 9 | Tap ON + `selftest sensorfault` 5 s later | serial: 21:33:54.857 COIL ON; 21:34:00.497 injected; 21:34:00.689 "Invalid measurement (I_car FLAT_SIGNAL) while energized. Relay OFF." COIL OFF; **coil OFF after 250 ms (PASS, limit 2000 ms)**, guardTrips=0. Path: controller's invalid-while-energized rule (first invalid window); the 5-window SENSOR_FAULT debounce is the backstop (1.08 s, 1st try). Owner observation: not reported | serial |
| 10 | guardTrips = 0 in normal operation | every [stat] line from all flashes before step 11: guardTrips=0 | serial |
| 11 | Tap ON + `selftest hang` (watchdog) | owner: "two clicks", "LED on" (which LED — being clarified). serial: 21:35:37.192 COIL ON; 21:35:42.579 hang; 21:35:44.599 guard dropped coil after 2039 ms (guardTrips 1, expected for this test); 21:35:48.404 task_wdt abort -> reboot, `RESET reason 6` (task WDT), GPIO12 LOW at 80 ms; after reboot coil OFF, gpio12=0, guardTrips=0 | owner + serial |
| 11 (follow-up) | Which LED, and its state | owner: the relay module has 2 LEDs (red = power, green = relay status); it was the green one, "steady". With mains OFF: green off, red on, contactor indicator OFF. Serial: gpio12=0 / coil OFF continuously from the reboot (21:35:49) on. Only two clicks were heard (pull-in, release), so the contactor did not re-energize after the guard drop. **Open:** whether the green LED was lit after the release while mains was ON was not confirmed — the mains-ON idle check was skipped by the owner. | owner + serial |
| 12 | `selftest panic` (firmware failure) | **NOT RUN** (skipped by the owner) | — |
| 9 (owner) | Click / LED observation for the sensor-fault trip | **NOT REPORTED** (serial evidence only) | — |

## Summary
PASS (owner + serial): continuity; boot with mains OFF; mains ON without click; 2 EN resets without click; 5 V idle 4.9 V; tap -> ON; 5 V with relay ON 4.8 V; tap same card -> OFF; guardTrips = 0 in normal operation.
PASS (serial): sensor fault -> coil OFF in 250 ms; loop hang -> guard drop in 2039 ms, then task-WDT reset with GPIO12 LOW at 80 ms.
Found and fixed on hardware: RFID self-check (antenna) bug; card tap did not start; 20 s no-current stop; one tap read twice (3 s hold-off).
Open / not done: green relay LED after the watchdog test (mains-ON idle check skipped); step 12 panic test; owner observation for step 9.

## Step 11 analysis (after the owner's question: what were the two clicks?)
| Time | Serial evidence | Click |
|---|---|---|
| 21:35:37.192 | `[relay] COIL ON GPIO12=HIGH (START)` after the card tap | 1 = pull-in |
| 21:35:42.579 | `selftest hang` — loop() stops | — |
| 21:35:44.599 | guard timer: heartbeat stale -> `digitalWrite(LOW)`, guardTrips 1 | 2 = release |
| 21:35:48.404 | task-WDT abort -> reboot (`RESET reason 6`), GPIO12 LOW at 80 ms | none expected |
| after reboot | `gpio12=0` = `digitalRead(GPIO12)` on every [stat] line; state IDLE | none |

The green relay-status LED reported "steady" matches the 7.4 s ON period between the clicks.
Code review: no re-energize path after a reset — boot state IDLE; no session or card grant in NVS; every ON path needs a new
card grant (startCharging) or PAUSED (resume / auto-resume); the guard drop is latched until the logic goes OFF.
New host test `test_coil_guard_timing` (1262 checks): latch holds while a resumed loop still wants ON; after a reset the fresh
interlock / RelayLogic / StartGuard cannot turn the coil ON and a remembered authId is rejected.
Guard timing: measured 2039 ms was heartbeat 2000 ms + 100 ms guard period. Changed to 1500 ms + 50 ms -> worst case 1550 ms
(host test, every timer phase). The firmware now records the drop time inside the guard (`lastGuardAgeMs`) and prints
`loopMaxOnMs` (longest loop period while ON) to show the 1500 ms limit has margin.

## v1.8.0 CT 50 Hz filter + adaptive gate (6th flash 22:23, app sha256 6d84e9c1780b4410bd9baa93b01be80cbb4f66a046c44a35a77b67c28bee169c)
Idle capture 22:25:00–22:27:50, `[ct]` line every 10 s (one window each), USB connected, **mains OFF** (filter at the 50 Hz fallback), enclosure open, coil OFF:
| | mean | max |
|---|---|---|
| broadband (raw) | 3.22 mV = 0.322 A | 11.18 mV = 1.118 A |
| filtered 50 Hz + h3–h7 | 0.58 mV = 0.058 A | 2.23 mV = 0.224 A |
| shown on TFT / app | 0.00 A on 18 of 18 lines | |
Floor: boot capture #1 (mean 0.092, sigma 0.105, max 0.368 A -> gate OFF 0.51 / ON 0.61 A), then **automatic idle re-capture #2** after 60 s
(mean 0.067, sigma 0.086, max 0.347 A -> gate OFF 0.41 / ON 0.50 A). No calibration-required flag. guardTrips=0, loopMaxOnMs=0 (coil not ON).
Idle capture 22:29:40–22:32:40, USB connected, **mains ON** (218.5–219.1 V), filter synced to the ZMPT 49.97–50.11 Hz, enclosure open, coil OFF:
| | mean | max |
|---|---|---|
| broadband (raw) | 3.34 mV = 0.334 A | 16.31 mV = 1.631 A |
| filtered 50 Hz + h3–h7 | 0.50 mV = 0.050 A | 2.26 mV = 0.226 A |
| shown on TFT / app | 0.00 A on 19 of 19 lines | |
Floor unchanged (idle re-capture #2; next periodic re-capture 10 min after it). guardTrips=0.
Pending (owner): the same capture with the enclosure closed. Steps 11 (repeat with mains ON) and 12 (panic) still to run on this flash.
| 11 (repeat, 6th flash, mains ON 219 V) | Tap ON + `selftest hang` | owner: 2 clicks; green LED off after the release; no click / flash during the reset and reboot; green LED off at idle after the reboot. serial: 22:36:04.116 COIL ON; 22:36:09.811 hang; 22:36:11.332 **guard dropped coil 1541 ms after the last heartbeat (PASS < 2000 ms)**, guardTrips 1; 22:36:15.509 task-WDT reset, `RESET reason 6`, GPIO12 LOW at 80 ms; after reboot IDLE, gpio12=0, guardTrips=0. loopMaxOnMs not captured (no [stat] line during the 5.7 s ON period). **PASS** | owner + serial |
| 12 (6th flash, mains ON) | Tap ON + `selftest panic` | owner: 2 clicks (pull-in, release); no click or flash during the reboot (green-LED state at idle afterwards not separately reported). serial: 22:38:11.669 COIL ON; 22:38:17.364 abort(); 22:38:17.615 "Rebooting..."; 22:38:18.313 `RESET reason 4` (panic), GPIO12 LOW at 80 ms; after reboot IDLE, gpio12=0, guardTrips=0, 217.6 V. The exact release instant is not in the log (CPU halted at abort, reset ~250 ms later). **PASS** | owner + serial |
