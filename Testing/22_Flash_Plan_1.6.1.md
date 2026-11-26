# Flash plan — firmware 1.6.0 → 1.6.1 (welded-contactor detection)

Status: **PLAN ONLY — nothing has been flashed.** Each step that writes to the ESP32 needs your explicit "go" for that exact command.

## 1. What changes
| | Running now (verified) | New |
|---|---|---|
| Version | `1.6.0` | `1.6.1` |
| Build folder | `firmware/build_fc_20261117/` | `firmware/build_1.6.1_20261117/` (copy: `Delivery/02_Firmware/compliance_20261117/`) |
| App image | 1,383,424 B, sha256 `13c49b1907ba5dced8f9ef0f5affadae700c9fcfed9462019043675edd433d69` | **rev. 2 (2026-11-18):** 1,384,256 B, sha256 `009f7f6f47e3f47bf43eb601c9e311643be361f14c1249b8d7ad07c17add867f` (build folder `firmware/build_1.6.1_20261118/`). Rev. 1 (`1bf607cb…`, approved first) is superseded |
| Bootloader / partition table | — | **byte-identical** to the flashed 1.6.0 (`cmp`) |
| Behaviour | — | + `CONTACTOR_WELDED`: current > 4.0 A (≥ 2× cut-off) for 5 s while the contactor is commanded OPEN, judged 3 s after opening → blocking, latched fault, relay forced OFF, event logged. Rev. 2 also fixes `backup export` (cfg/cal lines lacked their prefix in 1.6.0, so `restore` skipped config and calibration). Everything else unchanged |
| Build flags | `RELAY_HW_DISABLED=1`, real ADC, `DEMO_MODE=0` | same |
| NVS (0x9000, 20 KB: cards, Wi-Fi, cloud, calibration 840.2, cut-off 1.0 A) | — | **not written** by the app upload |

Evidence before flashing: host tests 301/301 (incl. `test_welded_contactor` 19/19), compile EXIT 0 (70 %), Simulator scenario (`compliance_test`).

## 2. Conditions
- Mains **not needed**. Plug may stay removed (safest). The relay stays hardware-disabled in both builds.
- Laptop: either; I record charger/battery for every reading. For the post-flash idle soak (step 6) I will ask for **battery** and **mains plugged in, no load**, to compare with today's 20:59 soak.
- ESP32 on COM7; no serial monitor open.

## 3. Step-by-step (I run these after your approval; evidence → `firmware/test_results/flash_1.6.1_<date>/`)
| # | Step | Command | Writes to device? |
|---|---|---|---|
| 1 | Pre-flash snapshot | serial `status`, `cal ?`, `cal thr`, `card list` (read-only) | no |
| 2 | Config backup | `python tools/backup_restore.py export pre_1.6.1_backup.txt` (sends `backup export`, read-only) | no |
| 3 | Raw NVS backup | `python -m esptool --chip esp32 --port COM7 read-flash 0x9000 0x5000 nvs_before_1.6.1.bin` (board resets; contains secrets → kept local) | no (read) |
| 4 | Running-image backup | `python -m esptool --chip esp32 --port COM7 read-flash 0x10000 0x1E0000 app_before_1.6.1.bin` (exact image now running, for rollback) | no (read) |
| 5 | **Flash** | `arduino-cli upload -p COM7 --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --input-dir D:\app\firmware\build_1.6.1_20261118 D:\app\firmware\smartcharge_wallbox` — expect "Hash of data verified" for each region, EXIT 0 | **yes — needs your approval** |
| 6 | Verify | boot log: `fw 1.6.1`, `RELAY: HW DISABLED`, `PARTITIONS … min_spiffs OK`; `status`: relay DISABLED, gpio12=0, no faults; `cal ?` / `cal thr`: factor **840.2 REFERENCE**, cut-off **1.00 A (set)**, CT SCT-013-100; `card list`: 1 card (Owner); raw NVS after flash vs before (`nvs_inspect.py`) → all match | no (read) |
| 7 | Idle check of the new fault | 5-min `tools/soak_idle.py 300` (read-only, mains in, no load, laptop on battery) → expect **no `CONTACTOR_WELDED`** (today's idle max 3.68 A raw < 4.0 A, bursts ≤ 2.5 s < 5 s) | no |

The welded-fault itself cannot be triggered safely on the bench (it needs real current through an open contactor). On-device it is verified only as "present and not false-tripping at idle"; the trip path is verified by host tests and the Simulator.

## 4. Stop conditions
- Any backup step fails or the NVS dump does not parse → **stop, no flash**.
- Upload without "Hash of data verified" for every region, or boot banner not `1.6.1` → stop, report, offer rollback.
- NVS after ≠ before → stop; restore only with your approval (`backup_restore.py restore pre_1.6.1_backup.txt`).
- `CONTACTOR_WELDED` raised during the idle soak → stop, report; clearing it (`CLEAR_FAULTS`) or rolling back needs your approval.

## 5. Rollback (needs your approval)
Re-flash the verified 1.6.0 build (NVS untouched):
```
arduino-cli upload -p COM7 --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --input-dir D:\app\firmware\build_fc_20261117 D:\app\firmware\smartcharge_wallbox
```
Fallback: write the image read back in step 4 — `python -m esptool --chip esp32 --port COM7 write-flash 0x10000 app_before_1.6.1.bin`.

## 6. Never in this plan
No calibration write (`cal *`), no threshold change, no `card` changes, no relay enable, no contactor energising, no merged image at 0x0, no eFuse, no wiring change.

## 7. Progress
2026-11-18 00:01–00:20: steps 1–4 done (read-only) — `firmware/test_results/flash_1.6.1_20261118/PRE_FLASH.md`. Step 2 exposed the `backup export` bug → stopped before step 5 as planned; firmware fixed (rev. 2) and tool fixed. **Waiting for approval of rev. 2.**

2026-11-18: rev. 2 approved and flashed — all regions hash-verified; boot `fw 1.6.1`; settings and raw NVS byte-identical; backup export fixed on the device. Step 7 (idle check) **skipped by owner**. Details: `firmware/test_results/flash_1.6.1_20261118/SUMMARY.md`.
