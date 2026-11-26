# Known Limitations & Future Work (2026-11-17)

Carries forward `Edge AI/Final/Limitations_and_FutureWork.md` (still valid) plus:

## Measurement / hardware
- **Noise (F9) — mostly fixed 2026-11-17:** after the user's rewiring the idle CT noise fell from ≈ 106 to ≈ 6–8 mV RMS; with the approved 1.0 A cut-off the idle current reads 0.00 A (plug removed). Single windows still reach ≈ 18–22 mV.
- **Voltage calibrated (F8 closed):** guarded `cal v 840.2` against the VA-Protector (222 V), 5/5 readings within ±1 %. The reference is the VA-Protector display, not a lab True-RMS meter.
- **Idle current jumps (accepted):** cut-off kept at 1.0 A by user decision; at idle 3.3 % (laptop on charger) to 12.4 % (on battery) of filtered readings show 1–3.2 A. Not caused by the USB ground loop. Raising to 2.5 A would leave ≈ 0.4 %.
- Current calibration pending a known-load test. Accuracy below ~1 A limited (1 A = 10 mV RMS).
- Firmware 1.6.0 is **flashed** (user-approved, relay hardware-disabled build); CT model reset to SCT-013-100 with approval.
- **Protection devices (Hardware verified, photo):** MCB bticino FA811C25 is **1P** (L only, C25) — not sufficient isolation; isolate with the **2P RCCB A60L (63 A, 30 mA) OFF and the plug removed**. Conductor rating ≥ 25 A **PENDING physical verification**.
- No contactor auxiliary contact (feedback inferred), no Control Pilot, no SoC, no house sensor.
- V and I sampled sequentially (≈ 0.6° skew assumed).

- **Mains-cord coupling (2026-11-17):** with the supply cord plugged in, the CT input picks up 50 Hz and shows ≈1.4–3 A at no load (above the 1.0 A cut-off); with the plug removed it reads 0 A. Fixed the same day by rerouting the CT lead: plug in, socket on, no load → 0.00 A (NO_LOAD).

## Software
- **Not provided (placeholders removed 2026-11-17):** background push notifications (alerts are in-app while the app runs), scheduled charging as a wallbox feature (the Twin/assistant plans timing; the user starts with the card), firmware OTA update, remote access beyond the cloud pairing.
- **Arabic (partial):** most labels, states, alerts and buttons on the main screens are Arabic; ≈ 60 distinct English strings remain in Arabic mode (long explanatory paragraphs, dynamic sentences with numbers such as billing period / forecast / demo steps, technical names). Mission Control and parts of Edge AI / Demo are still English. Measured with the QA capture (`screenshots_20261117/qa_report.json`).
- **Welded-contactor detection** is in the new firmware build (compiled, not flashed). The device runs 1.6.0 without it until a flash is approved.
- Offline goal parser is rule-based (keywords, %, kWh, A, clock times); unusual phrasing → the assistant asks.
- Backend Run 7 bundle still not deployed (`neonctl` login — owner). The 1.6.0 per-channel detail works with the deployed backend too (stored as JSON); new diagnosis findings appear only after the next deploy.
- Arabic translation of some older screens incomplete; Android rendering not checked on a phone in this run.
- Anomaly model trained on synthetic anomalies; forecast calibrated to one bill.

## Future work (ordered)
1. ~~Reroute the CT lead away from the mains cord~~ — done; idle current 0.00 A with the plug in.
2. ~~Flash 1.6.0~~ and ~~voltage recalibration~~ — done 2026-11-17.
3. Current calibration at a known load (after step 1); validation table §7 of the calibration guide.
4. Deploy backend (owner), optional Gemini key.
5. Contactor coil test with an approved plan; real sessions → retrain EV-only anomaly model.
