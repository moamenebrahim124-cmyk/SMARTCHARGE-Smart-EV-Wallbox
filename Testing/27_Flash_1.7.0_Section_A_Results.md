# Section A — results on the real ESP32 (2026-11-26, firmware 1.7.0 relay-OFF build)

Procedure: `firmware/docs/HARDWARE_TEST_PROCEDURE.md` §A. Build `firmware/build_20261126/fc`
(app sha256 `a639c97e…49db`, contains only the banner "HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)").
Conditions: ESP32 on the laptop USB (COM7); **mains disconnected** (owner instruction); coil never energized.
"Actual" = real serial output; physical observations (LED, click, TFT) are the owner's reports, marked **Owner:**.

| # | Expected | Actual (serial) | Pass/Fail |
|---|---|---|---|
| A1 | banner HW DISABLED; MEASUREMENT with ZMPT + SCT; `[relay] init GPIO12 driven LOW` first | `[relay] init GPIO12 driven LOW -> coil OFF (min OFF 30000 ms, heartbeat 2000 ms, max ON none)` printed before the banner; ` SmartCharge Wallbox  fw 1.7.0`; ` MEASUREMENT: REAL ADC1 (V=ZMPT101B GPIO35, I_ev=SCT-013-100 100A/1V GPIO34; no house CT)`; ` RELAY (contactor coil only): HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)`; ` PARTITIONS: app0 1920 KB (min_spiffs OK)` (`boot_log.txt`) | PASS (serial) |
| A2 | GPIO12 0 V during boot and 60 s; LED off; no click | serial: `[stat] … relay=OFF gpio12=0`, `coil out=OFF block=HW_DISABLED guardTrips=0` throughout (`physical_checks_serial.log`). **Owner: relay LED off, no click. Multimeter: skipped by owner (not measured).** | PASS (serial + owner observation); voltage not measured |
| A3 | every boot: GPIO12 0 V, no click, boot completes | 5 EN resets via RTS (21:16:02–21:16:52): 5/5 boots print `[relay] init GPIO12 driven LOW` then `fw 1.7.0`, no `invalid header`/panic (`a3_en_resets.txt`). 2 USB replugs by the owner at 21:27:17 and 21:27:51: both boots `coil out=OFF block=HW_DISABLED`, `GRID_LOST`, screen `NO_GRID` (`physical_checks_serial.log`). **Owner: no click, no LED during resets and replugs.** | PASS |
| A4 | mains OFF: voltage NO_AC 0 V, GRID_OFF, grid lost; new hw fields | `power.grid=false, gridMeasured=true`; `charging.state=GRID_OFF`; `sensors.detail.voltage.state=NO_AC, factor 840.2, cal REFERENCE, sensor ZMPT101B, pin 35`; GPIO35 pin mean 1766 mV, 10.8–12.1 mV RMS; `measurements.voltageV=0`; `hw.voltageSensor=ZMPT101B, relay=DISABLED, relayOutput=OFF, relayBlock=HW_DISABLED`; event `CRITICAL GRID_LOST` after boot, `[ui] screen NO_GRID` (`post_snapshot.txt`, `boot_log.txt`) | PASS |
| A4b | START rejected GRID_UNAVAILABLE | serial cmds: `REQUEST_AUTHORIZATION → GRID_UNAVAILABLE`, `START_CHARGING → GRID_UNAVAILABLE`, AI-origin `ai-` RESUME → `NOT_AUTHORIZED` (`a4b_commands.txt`). Real card 21:27:40 / 21:27:44: `[rfid] card detected uid=..E8:06`, `card •• E8:06 ignored: grid unavailable`, `[ui] screen NO_GRID` (`physical_checks_serial.log`). **Owner: TFT showed "grid unavailable".** | PASS |
| A4c | mains ON → GRID_RESTORED, ~230 V | **NOT RUN — mains stays disconnected (owner instruction)** | — |
| A5 | START with mains on → logic ON, GPIO12 stays 0 V | **NOT RUN — needs mains (START is refused without grid)** | — |
| A6 | START within 30 s → MIN_SWITCH_INTERVAL | **NOT RUN on device — needs mains**; host-tested only (`test_coil_interlock`) | — |
| A7 | unplug SCT-013 → CURRENT_SENSOR fault; replug clears | Unplugged (owner, ~23:25): `I_car GPIO34 MIDPOINT_OUT_OF_RANGE` (pin mean 505 mV vs ≈ 1655 normal), faults `CURRENT_SENSOR`, `SENSOR_FAULT`, sensors.current `ERROR`, `currentA = null` (`a7_unplugged.txt`). Replugged: `FAULT_CLEARED: CURRENT_SENSOR` 23:29:37, **re-raised 23:29:42** (`I_car MIDPOINT_OUT_OF_RANGE`), cleared again 23:29:57 — intermittent contact while seating the plug. **Then a false `CONTACTOR_WELDED` latched at 23:30:00** ("7.5 A for 5 s with the contactor commanded OPEN") although mains was disconnected and the coil never energized: the reconnected channel read 6–8 A of noise (`a7_replug_serial.log`). Afterwards bias normal (pin mean 1661–1665 mV) but noise 35–39 mV RMS = 3.5–3.9 A ghost (`after_ct_replug_meter.txt`), up from 19–27 mV before the unplug. | Fault raise/clear: PASS. **Finding: false CONTACTOR_WELDED (latched, blocks START) caused by CT-channel noise** |

## Findings that need attention
1. **False `CONTACTOR_WELDED` (latched)** after the CT replug: the current channel read 6–8 A with mains disconnected.
   The welded-contactor rule (> 4 A for 5 s while commanded open) cannot tell sensor noise from real current. The fault is
   still latched on the device and blocks START until cleared (`clear` / CLEAR_FAULTS). Root cause is the known CT wiring
   noise (F9) plus the disturbed connector; fix the wiring/connector before clearing, or it may re-trip.
   **Cleared on the owner's instruction at 23:32:59** (local serial `CLEAR_FAULTS` → ack `ok:true`, `faults: []`), and no
   re-trip in the following 60 s. But the idle ghost current was 3.86–4.05 A (pin 40.6 mV RMS) — at the 4.0 A welded
   threshold — so it **can trip again at any time** until the CT wiring noise is fixed (`clear_welded.txt`).
2. **Unexplained voltage-channel excursion at 21:29:56** (owner did not touch the ZMPT): `Sensor data implausible
   (V MIDPOINT_OUT_OF_RANGE)` → `VOLTAGE_SENSOR` + `SENSOR_FAULT` for ≈ 4 s, cleared 21:30:01; the USB link dropped at
   21:30:03. Suggests an intermittent ZMPT connection or a shared bias/ground problem (both channels showed midpoint
   excursions today). In a relay-live build this would end a session (safe direction) but it must be found before mains
   tests: check the ZMPT connector, the 3V3 bias dividers and the star ground.

## Other observations (serial)
- Stored settings unchanged: backup lines identical (`backup OK: 1 card(s), 3 restore lines, crc d47592cc` before and after);
  decoded NVS has the same 93 key/value entries before and after (raw page layout differs; secret values not decoded).
- Running image before the flash was byte-identical to `build_1.6.1_20261118` (rollback image available: `app_before_1.7.0.bin`).
- Cloud link back `ONLINE` within ~60 s of boot.
- **Current channel with nothing connected reads 1.9–2.7 A** (pin 19–27 mV RMS, above the 1.0 A cut-off, state OK) —
  the known wiring-noise issue (F9), present before the flash too (1.6.1: 1.90–2.05 A). Not caused by 1.7.0. It must be fixed
  before the welded-contactor idle check (threshold 4 A) and before calibration.

## Noise capture after the owner's wiring fix (2026-11-27 01:30, `cal noise 30`, mains disconnected, CT unloaded)
Evidence: `cal_noise_after_wiring_fix.txt`.

| Channel | Mean (120 windows) | Max window | In engineering units | Verdict |
|---|---|---|---|---|
| V (ZMPT, GPIO35) | 13.83 mV RMS | 50.34 mV | 11.6 V (max ≈ 42 V) | OK: far below the 100 V no-AC threshold; stays `NO_AC` |
| I_car (SCT-013, GPIO34) | 24.28 mV RMS | 88.81 mV | 2.43 A (max ≈ 8.9 A) | **Not OK**: above the 1.0 A cut-off → reads 1.6–3.3 A, state OK instead of NO_LOAD; firmware warns "too high for a usable cut-off" |

History of the idle CT pin noise: 2.5–4.7 mV (2026-10-19, good ground) · 6.2–8.1 mV (2026-11-17 after CT lead re-route) ·
19–27 mV (2026-11-26 before the CT unplug) · 35–41 mV (after the replug) · **24.3 mV mean / 88.8 mV peak (after today's fix)**.
→ improved vs. the post-replug state, but ≈ 3–4× worse than the 17 Nov re-route and ≈ 5–10× worse than 19 Oct.

Thresholds were **not** changed (suggested `inoise 7.28 A` is above the 3 A maximum and would hide real charging current).
The measured floors were stored as diagnostic NVS keys `sensorcal/vnoise`, `sensorcal/inoise` (no effect on control).
Welded-contactor risk: mean ghost 1.6–3.3 A is below the 4 A / 5 s rule, but window peaks reach ≈ 8.9 A — a sustained burst can still trip it.
