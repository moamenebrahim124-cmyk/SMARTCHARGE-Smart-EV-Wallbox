# House main CT (second SCT-013 on GPIO36) — ready, NOT enabled

Status: firmware support is complete behind `HOUSE_CT_INSTALLED` (default **0**). With 0, GPIO36 is
never read, load management reports DISABLED and never acts, and no house value is invented.
Do not build with 1 until the sensor below is fitted and checked.

## What it enables
- `LoadManager` (`src/core/LoadManager.h`, host test `test_load_manager`): pause charging when the
  house current is above the limit for 5 windows (≈ 1.2 s); resume only after it stays below
  `limit − 16 A − 4 A` for 60 s **and** ≥ 120 s since the last switch **and** the contactor minimum
  OFF time (30 s). A load-management pause also waits for the 30 s minimum ON time.
  Protective OFFs (STOP, faults, grid loss, undervoltage, interlock) are never delayed.
- With the CT fitted, an UNAVAILABLE house reading (sensor fault) **blocks START** (fail-safe).
- Limit: app Settings → House limit, `SET_CONFIG {"houseLimitA": …}` or serial `house limit <A>`
  (20–100 A, saved in NVS `houseLimA`). Set it to the main breaker rating (or lower).
- Telemetry: `loadManagement.source = "CT"`, `houseCurrentA`, `state`, `pausedByLM`, `reason`.

## Hardware
| Item | Requirement |
|---|---|
| Sensor | SCT-013-100 "100A/1V" (voltage output, internal burden). The current-output SCT-013-000 is NOT supported. |
| Position | Around ONE conductor (the phase, L) of the **house main**, upstream of the wallbox branch, so it measures house + EV. Never around L and N together (reads 0). |
| Pin | GPIO36 (VP), ADC1, input-only. Not used by anything else (`test_gpio_map`). |
| Bias | Same as the EV CT: 3V3 → 10 kΩ / 10 kΩ + 10 µF (+ 100 nF) → ≈ 1.65 V midpoint; CT between the midpoint and GPIO36. |
| Wiring | Short twisted/shielded lead, shield grounded at the ESP32 end only, away from mains cords, the 5 V adapter and the TFT bus; ground return to the common star ground. |
| Safety | Clamp-on only (no mains connection to the sensor). Fit it with the main supply isolated by a qualified person if the meter cabinet must be opened. |

## Bring-up procedure
1. Build with the flag (everything else unchanged):
   ```
   arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --build-path .build/housect --build-property "compiler.cpp.extra_flags=-DHOUSE_CT_INSTALLED=1" --libraries libraries --output-dir build_housect smartcharge_wallbox
   ```
   Flash only with the owner's approval (relay-OFF build: `RELAY_HW_DISABLED` stays 1).
2. Boot banner must show `I_house GPIO36`. `meter` → `I_house GPIO36 OK`, pin mean 1400–1950 mV.
3. Noise: house loads off as far as possible; `cal noise 30` reports only the EV CT — read the
   `I_house` line of `meter` a few times; idle pin AC should be < 4 mV RMS (< 0.4 A).
4. Calibration (known load on the house main, clamp meter on the same conductor):
   ```
   python firmware/tools/cal_current.py --channel i2
   ```
   (guarded: refuses clipped / flat / off-centre signals, < 20 mV at the pin, or a factor outside
   50–150 A/V; asks `yes` before `cal i2 ref <A>`). Target ±5 %.
5. Set the limit: `house limit <main breaker A>`; check `house` shows `LM=OK src=CT`.
6. Test with the procedure in `HARDWARE_TEST_PROCEDURE.md` §E (E1–E3).

## Rollback
Re-flash a build without the flag. The stored `i2` factor stays in NVS and is ignored.
