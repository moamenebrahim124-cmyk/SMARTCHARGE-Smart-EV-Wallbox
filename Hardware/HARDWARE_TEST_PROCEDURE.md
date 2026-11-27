# Hardware test procedure — firmware 1.7.0 (relay → contactor coil)

**Who fills this in:** you (the owner). Nothing here has been run on hardware by
the software side. Record what you actually observe in the **Actual** and
**Pass/Fail** columns; do not copy the expected value.

**Hardware assumed (owner-confirmed 2026-11-26):** ESP32 devkit · MFRC522 · TFT ·
relay module on **GPIO12** via BC547 (GPIO12 HIGH = relay ON, 10 kΩ base pull-down) ·
**SCT-013-100 (100 A/1 V) on the EV line, GPIO34** · **ZMPT101B on GPIO35, calibrated
(factor 840.2, 17 Nov)** (firmware `VOLTAGE_SENSOR_INSTALLED=1`, default) · no house CT.
No pin is moved by this firmware.

Because the voltage is measured, the wallbox needs **mains present (≥ 150 V)** to accept
START. Steps that press START are therefore done with mains ON, the box closed and — until
section C — the relay contacts **not connected** to the contactor coil.

**Safety rules for every test:** mains work only after safe isolation (2P RCCB OFF
**and** plug removed, verified dead, second person present). Tests marked **[MAINS]**
are done with the box closed. Never connect a vehicle before sections A–D pass and the commissioning checklist is signed.

Tools: USB serial console at 115200 baud (`python firmware/tools/serial_tool.py log 600`
or the Arduino IDE monitor), multimeter, clamp meter, a resistive load (e.g. 2 kW
heater, ≈ 9 A) for section D, stopwatch.

Serial lines referenced below:
`[relay] …` (every coil change) · `[stat] coil out=ON|OFF block=<reason> guardTrips=<n>` (every 10 s) ·
`[stat] … state=<STATE> … faults=0x..` · events such as `START refused: contactor minimum OFF time`.

---

## A. Default build — A1–A4, A7 with mains OFF; A5–A6 [MAINS] box closed, coil circuit disconnected

Flash the default build (`build_20261126/fc`, relay hardware-disabled).

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| A1 | Power the ESP32 over USB; read the boot banner | `RELAY (contactor coil only): HW DISABLED …`; `MEASUREMENT: REAL ADC1 (V=ZMPT101B GPIO35, I_ev=SCT-013-100 100A/1V GPIO34; no house CT)`; `[relay] init GPIO12 driven LOW -> coil OFF (min OFF 30000 ms …)` | | |
| A2 | Meter on GPIO12 vs GND during boot and for 60 s | 0 V throughout; relay LED off; no click | | |
| A3 | Press EN 5×, unplug/replug USB 2× | every boot: GPIO12 0 V, no click, boot completes | | |
| A4 | Mains OFF: `status` on serial; app → Charger tab | voltage `NO_AC` (0 V), state `GRID_OFF`, grid "Lost"; current `OK`/`NO_LOAD`; `hw.relay = DISABLED`, `hw.relayOutput = OFF`, `relayBlock = HW_DISABLED`, `hw.voltageSensor = ZMPT101B` | | |
| A4b | Mains OFF: tap card + START | START rejected `GRID_UNAVAILABLE` | | |
| A4c [MAINS] | Mains ON (box closed); multimeter L–N at a socket on the same circuit; `python firmware/tools/zmpt_check.py --dmm <V>` | `GRID_RESTORED` event; state `IDLE`; 50 Hz; script `PASS` (wallbox within ±1 % of the multimeter) | | |
| A5 [MAINS] | Tap an authorized card, press START in the app | state `CHARGING`, `relay=logicON`, **GPIO12 stays 0 V**, no click (`coil out=OFF block=HW_DISABLED`) | | |
| A6 [MAINS] | STOP, then START again within 30 s (new card tap) | START rejected `MIN_SWITCH_INTERVAL`; app: "switched off less than 30 s ago"; works after 30 s | | |
| A7 | Disconnect the SCT-013 plug while idle | after ≈ 2 s current channel invalid → `CURRENT_SENSOR` fault; START blocked; reconnect → fault clears | | |
| A8 | Mains OFF, CT unloaded: `python firmware/tools/noise_capture.py --note "laptop on battery"` | `PASS`: CT pin noise ≤ 4 mV RMS (≈ 0.4 A); voltage floor ≪ 100 V. Results in `test_results/noise_<date>/` | | |

## B. Relay driver only [MAINS] (box closed, coil circuit disconnected) — DEMO build

Flash the DEMO build (`build_20261126/demo`). Relay contacts still **not** connected to anything;
mains ON so the wallbox sees the grid.

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| B1 | Boot; read the banner | `ENABLED GPIO12 (DEMO_MODE: 60 s auto-stop, 65 s hard limit)`; `[relay] coil guard timer every 100 ms`; GPIO12 0 V | | |
| B2 | Within 30 s of boot: tap card + START | START rejected `MIN_SWITCH_INTERVAL` (min OFF also after reset) | | |
| B3 | After 30 s: tap card + START | relay clicks ON; GPIO12 ≈ 3.3 V; BC547 collector ≈ 0 V; `[relay] COIL ON GPIO12=HIGH`; `coil out=ON block=NONE` | | |
| B4 | Tap the same card | relay OFF immediately (< 1 s); session `STOPPED_BY_USER` | | |
| B5 | Start again after 30 s; wait | relay OFF at 60 s (`Demo auto-stop`); never ON beyond 65 s | | |
| B6 | Start; app STOP | relay OFF < 1 s (local app) | | |
| B7 | Start; then RCCB OFF for 10 s, then ON (ESP32 on USB so it stays powered) | relay OFF within ≈ 1 s of mains loss (`GRID_LOST`, session `GRID_LOSS`, state `GRID_OFF`); after mains returns: `GRID_RESTORED`, state `IDLE`, **relay stays OFF** (no auto-resume; card + START needed) | | |
| B7b | Start; unplug the SCT-013 while ON | relay OFF ≤ 2 s (invalid window while energized → trip); session ends with fault | | |
| B8 | Start; switch the Wi-Fi router off for 2 min | **relay stays ON** (local RFID session continues); app/cloud START/RESUME/settings refused `OFFLINE`; card tap still stops; after Wi-Fi returns, link `RECONNECTED` → `ONLINE` | | |
| B9 | 5 V rail at the relay module while it switches | ≥ 4.75 V; ESP32 does not reset (no new boot banner) | | |
| B10 | Read `guardTrips` after B3–B8 | `guardTrips=0` (no nuisance heartbeat trips) | | |

## C. Coil wired, no load [MAINS] — DEMO build

Isolate; wire the relay contacts **in series with the contactor coil only**; confirm
H1–H6 of `RELAY_CONTACTOR_COMMISSIONING.md` (coil voltage, relay contact rating vs coil
inrush, snubber, conductor size). Nothing plugged into the outlet. Close the box, restore mains.

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| C0a | **Mains OFF + isolated.** Fuses: T 2 A in the coil line, T 1 A on the HLK module input | both fitted, correct rating (checklist H18, H19) | | |
| C0b | E-stop wiring (mains OFF) | latching NC E-stop in series with the coil line; continuity through it when released, open when pressed (H20) | | |
| C0c | Earth continuity (mains OFF) | supply PE → outlet earth → enclosure ≤ 0.5 Ω (H21) | | |
| C0d | Terminal torque (mains OFF) | every power terminal at rated torque (H22) | | |
| C0e | Devices | MCB **C25**, RCCB marked **Type A**, VA-Protector OC **22 A** / OV 250 V / UV 190 V (H23–H25) | | |
| C1 | Mains on, idle 2 min | contactor open; outlet L–N 0 V (measure at a test socket/adaptor); no `CONTACTOR_WELDED` | | |
| C2 | Card + START (after 30 s from boot) | contactor pulls in audibly; outlet L–N ≈ mains voltage (meter) | | |
| C3 | Card tap | contactor drops out < 1 s; outlet 0 V | | |
| C4 | START, wait for 60 s auto-stop | drops out at 60 s | | |
| C5 | START, then RCCB OFF for 10 s, then ON (mains interruption). Note whether the ESP32 is on USB/backup (stays powered) or fed from the same mains (reboots) | contactor drops at once (coil unpowered). ESP32 powered: `GRID_LOST` ≤ 1 s, session `GRID_LOSS`, state `GRID_OFF`, coil logic OFF. Mains back: `GRID_RESTORED`, `IDLE`, **contactor stays open** — no automatic re-energizing; a new card tap + START is needed (and the 30 s min OFF applies). ESP32 rebooted: boots with the coil OFF, START refused for 30 s | | |
| C6 | Repeat C2/C3 ten times, 30 s apart | every cycle switches cleanly; ESP32 never resets; no contact chatter | | |
| C7 | Try START→STOP→START faster than 30 s | second START refused `MIN_SWITCH_INTERVAL`; contactor never cycles faster than 30 s | | |
| C8 | START (contactor ON), press the **E-stop** | contactor drops at once (independent of the ESP32). Serial: coil logic still ON, current → 0 → session `COMPLETED` after 20 s (no-load rule). Release E-stop: the contactor pulls in again **only if the session is still running** — so release it only after the session has ended or after a card-tap STOP | | |
| C9 | RCCB test button (mains ON, coil OFF) | RCCB trips; wallbox `GRID_LOST` → `GRID_OFF`; reset RCCB → `GRID_RESTORED`, no auto-start | | |

## D. Current calibration with a known resistive load [MAINS] — DEMO build

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| D1 | Plug the resistive load into the outlet; START; clamp meter on the outlet phase; `python firmware/tools/cal_current.py` | script `PASS` (within ± 5 % after the guarded `cal i1 ref <clamp A>`) | | |
| D2 | `status` / app | `hw.currentCal = REFERENCE`; power ≈ V × I for a resistive load (PF ≈ 1.0); energy counts up | | |
| D3 | Remove the load while ON | current → NO_LOAD; after 20 s the session completes (`COMPLETED`) | | |
| D4 | Stop, coil OFF, load still plugged in, 5 min | current 0 A; no `CONTACTOR_WELDED` | | |
| D5 | 30-min resistive-load soak: load on, START, `python firmware/tools/soak_logger.py --minutes 30 --note "2 kW heater"` | `summary.md` PASS: no faults, no invalid samples, V within 207–253 V, I steady (± 3 %), kWh ≈ P × 0.5 h; after STOP feel/IR-check contactor, terminals, plug (only warm); re-check terminal torque (H22) | | |

## E. Load management (only once a house CT is fitted)

There is no house current sensor today, so load management reports **DISABLED / UNAVAILABLE**
and does not act (it never invents a house reading). The logic is implemented and host-tested
(`core/LoadManager.h`): pause when house current > limit for 5 windows; resume when it stays below
`limit − 16 A − 4 A` for 60 s; automatic resume also waits ≥ 120 s since the last switch and the 30 s
min OFF; a load-management pause waits for the 30 s min ON (protective OFFs never wait).
Limit: app Settings / `SET_CONFIG houseLimitA` (20–100 A) or serial `house limit <A>`.

To test it after fitting a second SCT-013 on the house main (GPIO36) and building with `-DHOUSE_CT_INSTALLED=1`:

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| E1 | Set limit 25 A; charge ≈ 9 A; switch on a 2nd load so the house exceeds 25 A | after ≈ 1.2 s (5 windows) and ≥ 30 s after START: `PAUSED` by load management, contactor OFF | | |
| E2 | Remove the 2nd load (house < 5 A) | resumes automatically after 60 s below threshold and ≥ 120 s since the pause | | |
| E3 | Toggle the 2nd load every 10 s | contactor never switches more often than every 30 s ON / 30 s OFF | | |

## F. Full charge with the Mode-2 charger [MAINS] — commissioned build only

Only after A–D pass and the checklist in `RELAY_CONTACTOR_COMMISSIONING.md` is signed;
build with `-DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1`. Supervised, first 30 min.

| # | Step | Expected | Actual | Pass/Fail |
|---|---|---|---|---|
| F1 | Card + START, vehicle connected | contactor ON; current ≈ charger setting (e.g. 16 A ± 1 A) | | |
| F2 | 30 min supervised | no faults; contactor body temperature reasonable (record °C) | | |
| F3 | Overcurrent check: charger set above the wallbox limit | `OVERCURRENT` after 2 s; contactor OFF; latched | | |
| F4 | Wi-Fi off 5 min during charging | charging continues; STOP by card works | | |
| F5 | Card tap | contactor OFF < 1 s | | |
| F6 | (information) session length | the commissioned build stops a session cleanly (`AUTO_STOPPED`, "Maximum session time 24 h") only after 24 h of continuous charging; a pause restarts the count | | |

Tester: ____________________ Date: __________ Firmware build (sha256 of .bin): ____________________
