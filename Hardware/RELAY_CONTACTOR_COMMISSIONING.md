# Relay → contactor-coil commissioning (firmware 1.7.0)

Step-by-step bench/mains tests with expected results and blank "Actual" columns:
**`HARDWARE_TEST_PROCEDURE.md`**. First vehicle charge: **`FIRST_CHARGE_PROCEDURE.md`** (only after this checklist is signed). This file is the sign-off checklist that gates the
commissioned build.

Current hardware (owner-confirmed 2026-11-26): SCT-013-100 on the EV line (GPIO34), **ZMPT101B on
GPIO35, calibrated** (factor 840.2, 17 Nov), no house CT; relay on GPIO12 via BC547. Firmware default
`VOLTAGE_SENSOR_INSTALLED=1` (0 is only for bench boards without a ZMPT).

This document is the gate for the `MAINS_COMMISSIONED=1` firmware profile. The
build refuses to compile in that profile unless `-DHW_CHECKLIST_SIGNED=1` is
passed, and that flag may only be passed after **every** item below has been
measured and signed by a qualified person. Nothing in this repository proves
that the relay, the contactor or the charging circuit work physically; only
the measurements below can.

> SMARTCHARGE is a research prototype, not a certified EVSE. The software
> supervision (over/under-voltage, overcurrent, sensor faults, coil interlock)
> is **not** a certified protective function. The MCB, RCCB and VA-Protector
> are the protection.

## 1. What the firmware does (software, host-tested)

```
RFID card (MFRC522) ──► WallboxController ──► RelayLogic ──► CoilInterlock ──► GPIO12 ──► BC547 ──► relay IN
   authId, 60 s,          state machine,       min OFF 2 s,     see below          (1 kΩ,       (5 V, low-
   single use             START/STOP/PAUSE     fault = OFF                          10 kΩ        trigger)
                                                                                    to GND)         │
                                                                                                    ▼
                                                                    relay contacts ── 230 V ── CONTACTOR COIL
                                                                    (coil current only)            │
                                                                    contactor MAIN poles ── EV charging current
```

- The relay switches **only the contactor coil supply**. EV current flows through
  the contactor's main poles, **never through the relay**.
- `GPIO12 HIGH` ⇔ RelayLogic ON **and** every CoilInterlock condition holds:

| Condition | Effect when violated | Latched? |
|---|---|---|
| Build profile allows the relay (`RELAY_HW_DISABLED=0`) | pin LOW always | — |
| RelayLogic ON (RFID-authorized START bound to its `authId`; min OFF 30 s; no fault) | pin LOW | — |
| No blocking fault | pin LOW | until logic cycles OFF |
| Controller heartbeat (`loop()` called `service()`) younger than 2 s; checked also by an independent `esp_timer` every 100 ms | pin LOW | yes |
| Valid measurement window younger than 2 s (`kMeasurementStaleMs`; every installed channel valid) | pin LOW | yes |
| Grid measured present at the OFF→ON transition (only when a voltage sensor is fitted; without one grid is not measurable) | coil not energized | yes |
| No simulation / test override active | pin LOW | yes |
| Max ON time: DEMO 65 s (controller stops cleanly at 60 s); commissioned 24 h + 2 min (controller stops cleanly at 24 h) | pin LOW | yes |

- Anti-chatter (`core/SwitchTiming.h`): **min OFF 30 s** — START/RESUME inside it are rejected
  `MIN_SWITCH_INTERVAL` (also for 30 s after any reset); **min ON 30 s** — a load-management pause
  waits for it. Protective / user OFFs (STOP, faults, grid loss, undervoltage, interlock) are never delayed.
- Mains loss (ZMPT fitted): grid absent for 2 windows (≤ 1 s) → session ends `GRID_LOSS`, coil logic OFF,
  `GRID_OFF`; on return → `IDLE`, **never** an automatic re-start (new card tap required). Seen on the
  hardware while idle (`test_results/mains_checkpoint_20261117`: `GRID_LOST`, `GRID_OFF`, relay OFF);
  not yet observed with the coil energized (procedure B7 / C5).
- Session length (commissioned): clean stop after 24 h of continuous charging; independent coil backstop
  at 24 h + 2 min. 24 h at 16 A ≈ 88 kWh at the wall.
- "Latched" means the coil stays OFF until the controller itself switches the
  logic OFF (STOP, fault trip, session end). A recovered heartbeat or a fresh
  measurement can never re-energize the coil on its own. Because feedback in
  relay-live builds is **inferred from the coil output**, an interlock drop
  appears to the controller as a contactor-feedback mismatch → `CONTACTOR`
  fault → session ends.
- Boot / reset: `relay.begin()` is the first statement of `setup()`: LOW in
  the output latch, then `pinMode(OUTPUT)`, then LOW. During reset the pin is an
  input held LOW by the external 10 kΩ. Brown-out, watchdog (loop WDT) and
  panic resets therefore all release the coil in hardware.
- Loss of required communication: the **required** links are internal (the
  4 kHz measurement task and the controller loop). App / cloud loss does **not**
  stop a running session (user decision, Run 6 — STOP by card always works);
  remote START/RESUME/config are refused while OFFLINE.
- AI / cloud: commands with an `ai-` ID (AI proposal approved by the user) may
  only STOP/PAUSE (`core/CommandOrigin.h`); START needs a card tap at the box.
- Relay-live builds contain **no simulation hooks**: compile-time `#error` for
  simulated RFID or simulated meter; `/api/*/simulate`, serial sim commands,
  `meter test` injection and `house sim` are compiled out or refused.

Verified by: `firmware/test/run_all.sh` (suites `test_coil_interlock`,
`test_relay_logic`, `test_build_profiles`, `test_gpio_map`,
`test_welded_contactor`) and an `arduino-cli` compile of all profiles.
**Not verified:** any of it on the physical box with the coil connected.

## 2. Hardware checklist — measure, record, sign

Work only after the safe isolation procedure (`Delivery/08_Wiring_and_Safety.md`):
2P RCCB OFF **and** plug removed, verified dead, second person present.

| # | Item | How | Pass criterion | Measured value | Initials / date |
|---|---|---|---|---|---|
| H1 | Contactor model, coil voltage and coil type (AC/DC) recorded | read the nameplate | coil rated 230 V AC (or the voltage the relay actually switches) | | |
| H2 | Contactor main-pole rating | nameplate | AC-1 ≥ 25 A at 230 V (C25 MCB) | | |
| H3 | Relay module contact rating vs coil inrush | module datasheet + coil inrush (≈ 5–10× holding VA for AC coils) | relay contact rating ≥ coil inrush current at 230 V AC | | |
| H4 | Relay contacts are in series with the **coil only** | continuity, mains OFF | relay COM/NO open ⇒ coil circuit open; no main-pole conductor passes through the relay | | |
| H5 | Coil circuit protected | inspection | coil supply taken after MCB + RCCB (+ VA-Protector) and fused (H18) | | |
| H6 | Main conductors | inspection / gauge | ≥ 25 A rated (e.g. ≥ 4 mm² Cu) through MCB → RCCB → contactor → outlet | | |
| H7 | GPIO12 at reset | scope or meter on GPIO12 during 5× EN + 2× power cycle | LOW throughout, relay never clicks (done Oct 2026 without coil — repeat with coil wired) | | |
| H8 | Driver levels | meter: GPIO12 HIGH → BC547 collector ≈ 0 V; GPIO12 LOW → relay IN ≈ 5 V | relay ON only when GPIO12 HIGH | | |
| H9 | Relay supply | meter under coil switching | 5 V rail stays ≥ 4.75 V; ESP32 does not brown-out when the relay switches | | |
| H10 | Snubber / suppression | inspection | RC snubber or varistor across the AC coil (or across the relay contacts) fitted | | |
| H11 | Coil test without load | DEMO build, nothing plugged into the outlet, RFID tap + START | contactor pulls in; STOP / card tap / fault drop it within 1 s; 60 s auto-stop works | | |
| H12 | Main poles open when de-energized | meter across outlet L-N with coil OFF, mains ON | 0 V at outlet | | |
| H13 | Interlock drop | DEMO build: pull the CT/ZMPT connector (stale data) while energized | coil drops ≤ 2 s; `[stat] coil block=MEASUREMENT_STALE`; session ends with fault | | |
| H14 | Heartbeat guard | host-tested only (`test_coil_interlock`); production builds have no command that stalls `loop()` > 2 s. Record `guardTrips=0` after H11/H17 (no nuisance trips) | `guardTrips` stays 0 in normal use | | |
| H15 | Current calibration with a known resistive load | `cal i1 ref <A>` with clamp meter | within ±5 % (`hw.currentCal = REFERENCE`) | | |
| H16 | Welded-contactor idle check | 5 min, mains on, coil OFF, no load | no `CONTACTOR_WELDED` | | |
| H17 | Full charge test with the Mode-2 charger | commissioned build, vehicle connected, supervised | start by card only; current ≤ charger setting; STOP by card and app; grid loss stops | | |
| H18 | Coil fuse | inspection | **T 2 A** fuse (slow-blow, for the AC coil inrush) in the coil supply line, after MCB + RCCB | | |
| H19 | HLK 230 V → 5 V module fuse | inspection | **T 1 A** fuse on the HLK-PM module's 230 V input | | |
| H20 | E-stop in series with the coil line | inspection + test (C8): press while the contactor is ON | latching NC mushroom E-stop in series with the coil supply (after the relay contacts); pressing drops the contactor **independently of the ESP32**; reset needs a deliberate twist/pull | | |
| H21 | Earth continuity | low-ohm tester, mains OFF + isolated | PE continuous supply → outlet earth contact → metal enclosure / DIN rail; ≤ 0.5 Ω (or the local wiring-rules limit) | | |
| H22 | Terminal tightness | torque screwdriver | every power terminal (MCB, RCCB, VA-Protector, contactor, outlet, PE) tightened to the device's rated torque; re-checked after the 30-min soak (H26) | | |
| H23 | RCCB Type A + test button | marking + test button with mains ON | device marked **Type A** (current A60L: type not yet recorded from the photo); test button trips it | | |
| H24 | MCB rating | marking | **C25** (bticino FA811C25) — matches ≥ 25 A conductors (H6) | | |
| H25 | VA-Protector settings | its display/menu | **OC 22 A**, OV 250 V, UV 190 V (firmware UV pause 195 V stays above 190 V) | | |
| H26 | 30-min resistive-load soak | `python firmware/tools/soak_logger.py --minutes 30` with a 2 kW heater (≈ 9 A), DEMO or commissioned build | `summary.md` verdict PASS (no faults, no invalid samples), kWh ≈ P × 0.5 h ± 5 %, contactor / terminals / cable only warm to the touch (record °C if an IR thermometer is available) | | |

Sign-off (qualified person): ____________________ Date: __________

## 3. Building each profile

`arduino-cli` path: `C:\Users\<you>\AppData\Local\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`
(run from `D:\app\firmware`).

Default (safe, relay held LOW) — this is what should be on the box until H1–H16 pass:
```
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --build-path .build/fc --libraries libraries --output-dir build_20261126/fc smartcharge_wallbox
```
DEMO (approved demo only, no load connected, 60 s):
```
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --build-path .build/demo --build-property "compiler.cpp.extra_flags=-DRELAY_HW_DISABLED=0 -DDEMO_MODE=1" --libraries libraries --output-dir build_20261126/demo smartcharge_wallbox
```
Commissioned (only after this checklist is signed):
```
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --build-path .build/commissioned --build-property "compiler.cpp.extra_flags=-DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1" --libraries libraries --output-dir build_commissioned smartcharge_wallbox
```
Flash (any profile; COM port as on your PC):
```
arduino-cli upload --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs -p COM7 --input-dir <output-dir> smartcharge_wallbox
```

## 4. What to look for on the serial console (115200 baud)

- Boot banner: `RELAY (contactor coil only): HW DISABLED …` / `ENABLED GPIO12 (DEMO_MODE …)` / `ENABLED GPIO12 (MAINS_COMMISSIONED …)`.
- `[relay] init GPIO12 driven LOW -> coil OFF …` before anything else.
- Every 10 s: `[stat] coil out=ON|OFF block=<reason> guardTrips=<n>`.
- Transitions: `[relay] COIL ON  GPIO12=HIGH (START)` / `[relay] COIL OFF GPIO12=LOW (…, interlock …)`.
- Telemetry (`device.hw`): `relay`, `relayOutput` (`ON`/`OFF`), `relayBlock`, `contactor` (`SIMULATED` / `INFERRED`).
