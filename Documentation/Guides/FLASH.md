# Firmware 1.6.0 — build artifacts & flash command (OWNER ONLY — not flashed)

Built 2026-11-17 from `D:\app\firmware\smartcharge_wallbox` (sketch.yaml FQBN `esp32:esp32:esp32:PartitionScheme=min_spiffs`).
Result: `Sketch uses 1383279 bytes (70%)`, `Global variables use 93864 bytes (28%)` — log `firmware/test_results/fullcompletion_20261117/fw_build_main.log`. Checksums: `SHA256SUMS.txt`.

Build flags (defaults): `METER_BACKEND=METER_ADC` (real sensors), **`RELAY_HW_DISABLED=1`** (GPIO12 held LOW — no relay/contactor switching), `DEMO_MODE=0`, `HOUSE_CT_INSTALLED=0`, `HW_SIMULATED=1` (contactor feedback inferred/simulated).
Note: the device currently runs the Oct 20 **DEMO** build (relay live). This build is the safer default; a DEMO variant was deliberately not built.

## Before flashing
1. Backup NVS-held settings: `cd D:\app\firmware\tools && python backup_restore.py export backup_before_1.6.0.txt` (the Oct 20 firmware may not know `backup export` → record `card list`, `cal ?`, `status` manually, see `Edge AI/Hardware_BringUp.md` §1).
2. Nothing connected to mains during the flash.

## Flash (choose one)
```
"%CLI%" upload -p COM7 --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --input-dir D:\app\firmware\build_fc_20261117 D:\app\firmware\smartcharge_wallbox
```
or with esptool, from this folder (standard ESP32 offsets; `upload` does **not** erase NVS, cards/Wi-Fi/calibration stay):
```
python -m esptool --chip esp32 --port COM7 --baud 921600 write_flash -z 0x1000 smartcharge_wallbox.ino.bootloader.bin 0x8000 smartcharge_wallbox.ino.partitions.bin 0xe000 <arduino-esp32>\tools\partitions\boot_app0.bin 0x10000 smartcharge_wallbox.ino.bin
```
(`smartcharge_wallbox.ino.merged.bin` = single image written at 0x0. Do **not** use it for this update: it can overwrite the NVS region (cards, Wi-Fi, calibration).)

## After flashing — read-only regression
`python serial_tool.py log 15 --reset` → banner `fw 1.6.0`, `PARTITIONS … (min_spiffs OK)`, `RELAY: HW DISABLED`.
`status` → `sensors.detail.voltage.state` = `NO_AC` with mains off; `sensors.detail.current.cal` = `NOMINAL`; `device.config.ct` = `SCT-013-100`.
`meter` → per-channel lines with `ac … mV rms`, "voltage calibration: PENDING PHYSICAL VERIFICATION".
`cal thr` → `noac 100.0 V (default) | inoise 0.40 A (default)`.
Then follow `../07_Sensor_Calibration_Guide.md`.
