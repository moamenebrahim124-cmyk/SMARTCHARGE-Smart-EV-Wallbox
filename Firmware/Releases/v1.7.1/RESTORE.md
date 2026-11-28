# Firmware 1.7.1 — recoverable baseline (relay-OFF build, flashed 2026-11-28)

Source: git tag `fw-v1.7.1` (commit a8558ed, branch feature/fw-1.7.0-relay-coil-interlock).
Build: default profile (RELAY_HW_DISABLED=1, GPIO12 held LOW), mains-presence "No AC" rule.
App image sha256 3049f1aa… matches firmware/test_results/flash_1.7.1_20261128/RESULTS.md.

Restore (app partition only, keeps NVS calibration / cards / Wi-Fi):

    esptool --chip esp32 --port COM7 --baud 921600 write-flash 0x10000 smartcharge_wallbox.ino.bin

Check after restore: boot banner shows fw 1.7.1 and `RELAY ... HW DISABLED`.
