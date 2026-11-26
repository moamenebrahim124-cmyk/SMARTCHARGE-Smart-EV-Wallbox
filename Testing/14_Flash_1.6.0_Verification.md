# Flash & verification — firmware 1.6.0 (2026-11-17)

Evidence folder: `D:\app\firmware\test_results\flash_1.6.0_20261117\`.

## 1. Backup
- The Oct 20 firmware (`1.0.0-sim`, DEMO build) has no `backup export` → manual read-only capture (`manual_backup_raw.txt`: `card list`, `cal ?`, `status`, `help`) **plus** a raw NVS dump `nvs_before_1.6.0.bin` (esptool `read-flash 0x9000 0x5000`, 20,480 B, sha256 `4a960f87…e126e6`). Contains Wi-Fi/cloud secrets → local only.
- Parsed with `firmware/tools/nvs_inspect.py` → readable; summary `BACKUP_SUMMARY.md`.
- Finding: NVS held **`ct = SCT-013-030`** (the Oct 20 firmware ignored it and reported SCT-013-100) — earlier "F7 resolved" note was wrong and has been corrected.

## 2. Flash
`arduino-cli upload -p COM7 --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --input-dir build_fc_20261117` → bootloader 0x1000, partitions 0x8000, boot_app0 0xe000, app 0x10000 (1,383,424 B), **all "Hash of data verified"**, EXIT 0 (`flash.log`). NVS not written. Old/new partition tables identical.

Boot (`boot_log.txt`): `fw 1.6.0`, `RELAY: HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)`, `PARTITIONS: app0 1920 KB (min_spiffs OK), nvs @0x9000 20 KB`, TFT regs 9C/FC, RFID self-check OK.

## 3. Restore check
Raw NVS after flash (`nvs_after_1.6.0.bin`) vs before: **all MATCH** — cards (1, `7C:ED:E8:06` Owner), sensorcal (`v 869.1 reference`, `i1_src/i2_src nominal`), wallbox (`ct SCT-013-030`, limit 20 A, auto-stop 0, house 40 A, name, sessNo 2449); Wi-Fi/cloud keys present and identical. No restore writes needed.

Then, approved by the user: one `cal ct reset` → NVS (`nvs_after_ct_reset.bin`) `ct = SCT-013-100`; cards and calibration unchanged; 1.6.0 also stored its undervoltage defaults (195 V/10 s, 200 V/30 s). No other calibration command was run.

## 4. Read-only checks — laptop ON BATTERY (PowerOnline False, discharging 66 %), mains to the box OFF
`status`: fw 1.6.0 · `hw.relay DISABLED` · contactor SIMULATED · ct SCT-013-100 · state GRID_OFF · contactor OPEN · faults none · voltageV 0 · currentA 10.72 · power 0 · sensors voltage OK / current OK, powerValid true.

10 × `meter` (`readings_battery.txt`):
| Channel | State | min mV | max mV | mean mV | pin AC RMS | engineering |
|---|---|---|---|---|---|---|
| V GPIO35 (factor 869.1, REFERENCE_UNVERIFIED) | NO_AC ×10 | 1662–1686 | 1863–1937 | 1767.8–1785.0 (1773.9) | 43.9–49.5 mV (46.6) | 0 V shown (noise = 38–43 V) |
| I_car GPIO34 (100 A/V, NOMINAL) | OK ×10 | 1451–1465 | 1861–1874 | 1638.4–1675.1 (1659.9) | 100.8–111.2 mV (106.3) | **10.1–11.1 A ghost**, reported as-is |

Same session with the laptop charger connected (before): V 64.9 mV RMS, I 92.4 mV RMS. On battery the current noise did **not** fall → the dominant noise source is inside the box, not the laptop ground loop.

## 5. Relay disabled — evidence (not toggled)
`config.h` `RELAY_HW_DISABLED 1` · boot banner · `status` `hw.relay = "DISABLED"` · `[stat] relay=OFF gpio12=0` throughout.

## 6. RFID (`rfid_test.txt`, 75 s)
- `[rfid] card detected uid=..E8:06 (4 bytes)` → `card •• E8:06 ignored: grid unavailable`
- `[rfid] card detected uid=..B3:00 (7 bytes)` → ignored: grid unavailable
- `[rfid] card detected uid=..19:90 (7 bytes)` → ignored: grid unavailable
- State stayed `GRID_OFF`, contactor OPEN, relay OFF, no session.

Reader and UID decoding work (the enrolled card is recognised by UID), but ACCESS GRANTED / DENIED **cannot be shown with mains off**: the firmware ignores card authorization while the grid is unavailable (existing design; TFT shows "Grid unavailable"). Verifying GRANTED/DENIED needs the grid present (mains checkpoint). Two different 7-byte UIDs were read for the "unauthorized" tap(s).

**TFT (user-confirmed 2026-11-17):** "Grid unavailable" for the taps — consistent with the serial log. RFID GRANTED/DENIED retest is moved to the mains checkpoint.

## 7. Not as expected
1. Stored CT model was SCT-013-030 (now reset to SCT-013-100 with approval).
2. Current ghost 10–11 A at no load, on battery — F9 is internal; current calibration still blocked.
3. RFID GRANTED/DENIED not observable with mains off (by design).
4. One `status` capture had a log line spliced in (fields read by pattern). One `[stat]` line showed heap 44,824 B (transient; next line 113,544 B).
