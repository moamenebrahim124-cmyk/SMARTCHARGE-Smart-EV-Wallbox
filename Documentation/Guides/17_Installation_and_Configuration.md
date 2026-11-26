# Installation & Configuration

## App (Android)
1. Install `03_App/SmartCharge-1.6.0.apk` (allow installs from this source). Debug-key signed — not for Play Store.
2. First start: Arabic by default. Settings → Language → العربية / English (saved on the phone). Settings → Theme → light / dark (saved).
3. Connection:
   - **Local:** join the wallbox Wi-Fi (`SmartCharge-WB001`, AP mode) or the same home Wi-Fi; wallbox host default `192.168.4.1`.
   - **Internet:** Settings → Connection → Internet → pair with the code shown on the TFT (`cloud pair` on serial). Backend URL is built into the APK.
   - **Simulator:** Settings → Connection → Simulator (no hardware).
4. Electricity tariff: Settings → Electricity tariff. Versioned Egyptian tables with source and effective date (`lib/models/tariff_versions.dart`); the pre-Aug-2026 table reproduces the July 2026 bill; the table from 2026-08-01 is marked ≈. Verify against your own bill.
5. Charger current limit, auto-stop energy, undervoltage policy (195 V/10 s, 200 V/30 s; > 190 V enforced): Settings → Wallbox.

## Firmware configuration (serial 115200, COM7)
| What | Command | Persisted |
|---|---|---|
| Wi-Fi | `python firmware/tools/provision_wifi.py` (you type the password) | NVS |
| Cards | `card add <label>` + tap, `card list`, `card del <i>` | NVS |
| Cloud | `cloud provision <url> <key>`, `cloud pair` | NVS |
| Undervoltage | `uv <stopV> <stopS> <resumeV> <resumeS>` | NVS |
| Calibration / thresholds | see `07_Sensor_Calibration_Guide.md` (guarded; write commands only with approval) | NVS `sensorcal` |
| Backup | `python firmware/tools/backup_restore.py export <file>`; raw NVS: `esptool read-flash 0x9000 0x5000` (contains secrets — keep local); inspect: `python -I firmware/tools/nvs_inspect.py <bin>` | — |

Current device configuration (2026-11-17): voltage factor 840.2 (REFERENCE), CT SCT-013-100 nominal 100 A/V, current cut-off 1.0 A, no-AC 100 V (default), 1 card (Owner).

## Backend
See `12_Build_and_Deploy.md`. Environment variables (`cloud/.env.example`, placeholders only): `DATABASE_URL`, `REGISTRATION_KEY`, optional `GEMINI_API_KEY`, `AGENT_*`. Deployment needs the owner's `neonctl auth` — commands in `18_Backend_Deploy_Final.md`.
