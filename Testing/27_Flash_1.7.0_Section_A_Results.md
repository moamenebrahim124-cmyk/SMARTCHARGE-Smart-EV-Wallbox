# Section A — results on the real ESP32 (2026-11-26, firmware 1.7.0 relay-OFF build)

Procedure: `firmware/docs/HARDWARE_TEST_PROCEDURE.md` §A. Build `firmware/build_20261126/fc`
(app sha256 `a639c97e…49db`, contains only the banner "HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)").
Conditions: ESP32 on the laptop USB (COM7); **mains disconnected** (owner instruction); coil never energized.
"Actual" = real serial output only. Physical observations (LED, click, multimeter, TFT) are marked
**OWNER** and left for the owner.

| # | Expected | Actual (serial) | Pass/Fail |
|---|---|---|---|
| A1 | banner HW DISABLED; MEASUREMENT with ZMPT + SCT; `[relay] init GPIO12 driven LOW` first | `[relay] init GPIO12 driven LOW -> coil OFF (min OFF 30000 ms, heartbeat 2000 ms, max ON none)` printed before the banner; ` SmartCharge Wallbox  fw 1.7.0`; ` MEASUREMENT: REAL ADC1 (V=ZMPT101B GPIO35, I_ev=SCT-013-100 100A/1V GPIO34; no house CT)`; ` RELAY (contactor coil only): HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)`; ` PARTITIONS: app0 1920 KB (min_spiffs OK)` (`boot_log.txt`) | PASS (serial) |
| A2 | GPIO12 0 V during boot and 60 s; LED off; no click | serial: `[stat] … relay=OFF gpio12=0`, `[stat] coil out=OFF block=HW_DISABLED guardTrips=0` (pin read-back by firmware). **Multimeter / LED / click: OWNER** | serial PASS; physical pending |
| A3 | every boot: GPIO12 0 V, no click, boot completes | 5 EN resets via RTS at 21:16:02–21:16:52: 5/5 boots print `[relay] init GPIO12 driven LOW` then `fw 1.7.0`; no `invalid header`, no panic (`a3_en_resets.txt`). **Click/LED during those resets and 2× USB replug: OWNER** | serial PASS (5/5 EN); USB replug + physical pending |
| A4 | mains OFF: voltage NO_AC 0 V, GRID_OFF, grid lost; new hw fields | `power.grid=false, gridMeasured=true`; `charging.state=GRID_OFF`; `sensors.detail.voltage.state=NO_AC, factor 840.2, cal REFERENCE, sensor ZMPT101B, pin 35`; GPIO35 pin mean 1766 mV, 10.8–12.1 mV RMS; `measurements.voltageV=0`; `hw.voltageSensor=ZMPT101B, relay=DISABLED, relayOutput=OFF, relayBlock=HW_DISABLED`; event `CRITICAL GRID_LOST` after boot, `[ui] screen NO_GRID` (`post_snapshot.txt`, `boot_log.txt`) | PASS |
| A4b | START rejected GRID_UNAVAILABLE | serial cmd (no card): `REQUEST_AUTHORIZATION → GRID_UNAVAILABLE`, `START_CHARGING → GRID_UNAVAILABLE`; extra: AI-origin `ai-a4b-3 RESUME_CHARGING → NOT_AUTHORIZED` (AI gate on device) (`a4b_commands.txt`). **Real card tap: OWNER** | serial PASS; card tap pending |
| A4c | mains ON → GRID_RESTORED, ~230 V | **NOT RUN — mains stays disconnected (owner instruction)** | — |
| A5 | START with mains on → logic ON, GPIO12 stays 0 V | **NOT RUN — needs mains (START is refused without grid)** | — |
| A6 | START within 30 s → MIN_SWITCH_INTERVAL | **NOT RUN on device — needs mains**; host-tested only (`test_coil_interlock`) | — |
| A7 | unplug SCT-013 → CURRENT_SENSOR fault ≈ 2 s; replug clears | **OWNER** (physical unplug) | pending |

## Other observations (serial)
- Stored settings unchanged: backup lines identical (`backup OK: 1 card(s), 3 restore lines, crc d47592cc` before and after);
  decoded NVS has the same 93 key/value entries before and after (raw page layout differs; secret values not decoded).
- Running image before the flash was byte-identical to `build_1.6.1_20261118` (rollback image available: `app_before_1.7.0.bin`).
- Cloud link back `ONLINE` within ~60 s of boot.
- **Current channel with nothing connected reads 1.9–2.7 A** (pin 19–27 mV RMS, above the 1.0 A cut-off, state OK) —
  the known wiring-noise issue (F9), present before the flash too (1.6.1: 1.90–2.05 A). Not caused by 1.7.0. It must be fixed
  before the welded-contactor idle check (threshold 4 A) and before calibration.
