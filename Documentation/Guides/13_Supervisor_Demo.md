# Supervisor Live-Demo Script (≈ 15 min)

Each step says **REAL** (physical hardware, verified before) or **SIM** (Simulator — every screen shows `SIMULATION MODE — NO REAL HARDWARE CONTROL`). Nothing simulated is presented as a real reading.

Pre-demo checklist (owner): ESP32 powered from the 5 V adapter, mains **OFF** unless a mains checkpoint was approved; phone with SmartCharge APK on the same Wi-Fi; two RFID cards (Owner `..E8:06`, unknown `..23:07`).

| # | What to show | Mode | Expected | Verified status |
|---|---|---|---|---|
| 1 | Boot screen on the TFT, "Please scan RFID" | REAL | TFT UI, `tft health` 9C/FC | verified Oct 2026 (Phase 1–2) |
| 2 | Unknown card → Access Denied; Owner card → Access Granted, ~1.2 s "Checking card…" | REAL | 5/5 cards earlier | verified (card_test_20261013) |
| 3 | App dashboard: device online, **per-sensor status** tiles (Charger tab) | REAL | voltage: NO AC (mains off) instead of a ghost value; current: NO LOAD or INVALID per channel | **needs the 1.6.0 firmware flashed** (owner decision). On the current 1.0.0-sim build the app shows the ghost 50 V / 8 A — explain it as the F9 noise finding |
| 4 | Serial `meter` on the laptop: pin min/max/mean, AC RMS, factor provenance, "voltage calibration PENDING" | REAL (read-only) | as in `07_Sensor_Calibration_Guide.md` §4 | 1.6.0 output only after flashing |
| 5 | Start charging requires RFID (START without card rejected) | SIM | `NOT_AUTHORIZED` | tests |
| 6 | Normal charging session, energy & EGP cost, tier alert | SIM | live ring, cost card, ≈ labels | tests |
| 7 | Overcurrent spike 24 A → trip after > 2 s | SIM (Simulator → Abnormal) | FAULT, contactor open | tests |
| 8 | **Voltage sensor disconnected** → current stays visible, voltage "DISCONNECTED?", power null, charging blocked | SIM (Abnormal → "Voltage sensor disconnected") | per-channel behaviour = firmware 1.6.0 | `sensor_validity_test` |
| 9 | Grid loss / undervoltage pause/resume; network loss → session continues, STOP always accepted, START rejected OFFLINE | SIM | banners, events | tests |
| 10 | Assistant: type "عايز العربية تكون جاهزة الساعة 7 الصبح", answer SoC/capacity → plan with time, kWh, EGP, feasibility | SIM / offline parser | plan; approval button runs it in the Simulator only | `local_intent_test` |
| 11 | Digital Twin What-If: charge now vs cheapest window | SIM | cost/finish comparison | twin tests |
| 12 | Edge-AI anomaly replay | SIM (synthetic data, labelled) | warnings on injected clips | anomaly tests |

Never in the demo without separate written approval: relay/contactor energized, mains connection, real charging, calibration writes.

Talking points: AI recommends timing only; RFID is mandatory; the box switches on/off only (no Control Pilot, no SoC); MCB/RCCB/VA-Protector are the real protection.
