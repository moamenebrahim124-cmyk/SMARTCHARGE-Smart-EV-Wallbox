# Build & Deployment Guide

Tools on this PC: arduino-cli `C:\Users\dwida\AppData\Local\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe` (core esp32 3.3.12), Flutter `D:\src\flutter\bin\flutter.bat` (set `HOME=%USERPROFILE%`), Node 22, Python 3, MinGW g++ 6.2.

## Firmware
```
cd D:\app\firmware
"%CLI%" compile --build-path .build\fc --libraries libraries --output-dir build_fc_20261117 smartcharge_wallbox
```
`sketch.yaml` pins `esp32:esp32:esp32:PartitionScheme=min_spiffs` (the default partition fails by design with `#error`). Default build = real ADC, **relay hardware-disabled** (`RELAY_HW_DISABLED=1`), `DEMO_MODE=0`, no house CT. Flash (owner only): `02_Firmware/FLASH.md`.

Host tests: `cd D:\app\firmware\test && bash run_all.sh`.

## App
```
cd D:\app\smartcharge
flutter analyze
flutter test
flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=<live backend URL from handoff §8g>
```
Signing: debug key (as in previous releases); keystore/credentials are not part of the delivery.

## Backend
```
cd D:\app\cloud && npm ci && npm test
```
Deploy (owner, not performed): `Edge AI/Final/Deploy_Forecast_Endpoint.md` (`npx neonctl@8.11.3 auth`, deploy, post-checks, rollback). The per-channel sensor contract needs no migration. Any future migration: create a **Neon branch** first, apply there, run `npm test` + smoke against the branch, only then the production branch.

## Edge AI
```
cd D:\app\edge_ai && python -m pytest -q tests      (EDGE_AI_SLOW=1 → full retrain reproduction)
```
