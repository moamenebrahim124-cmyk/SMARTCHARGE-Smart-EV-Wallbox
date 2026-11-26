# SmartCharge — Supervisor demo guide

Firmware: DEMO build (`build_demo`, internal flag DEMO_MODE=1). App: 1.2.0.
Contactor outputs (terminals 2 / 4) are **not connected** — no socket, no load. Lid closed, hands clear.
After the demo: re-flash the main build (`build_meter`, RELAY_HW_DISABLED=1).

## Demo script (≈ 8 min)

| # | You do | TFT shows | App shows | Say |
|---|---|---|---|---|
| 1 | Power the box (USB + 5 V adapter). Open the app, check Settings → version **1.2.0**. | "Starting…" → "Please scan RFID", live V / Hz / I\*, "LM: house CT not installed" (no house CT exists) | Dashboard: live V, Hz, current "A\*", energy, connection online | "Everything you see is live data from the sensors in the box." |
| 2 | Point at the VA-Protector. | V ≈ VA-Protector (±2 %), 50.0 Hz | Same V / Hz | "Voltage is calibrated against a reference meter; frequency comes from zero crossings." |
| 3 | Point at I\*. | I\* ≈ 4–6 A with no load | Current "A\*" | "Current: calibration pending — the CT channel has a known noise issue we have traced to the supply/ground wiring; fix is planned." |
| 4 | Tap the **Owner** card. | "Checking card…" → "Access Granted / Welcome, Owner" | Ready to start | "RFID authorization against the card directory stored on the ESP32." |
| 5 | Press **START** in the app (or tap START flow). | "CHARGING", "Relay ON", kWh + EGP\* + "stop in 60s" | Charging, live values, energy rising | (relay click + contactor clunk) "The ESP32 drives the contactor through the relay." |
| 6 | Tap the **same card**. | "COMPLETED — Stopped, tap card to charge again", "Relay OFF" | Session ended, in history | (click) "Stop by card tap — only the card that started the session can stop it." |
| 7 | Card again → app START, wait 60 s (talk meanwhile). | Countdown → COMPLETED | Session auto-stopped | "Safety timer for this test setup: the relay is never on longer than 60 s." |
| 8 | (only if asked) Serial: `meter test vscale 1.15` while charging, then `meter test off`. | FAULT (red) "VOLTAGE_OUT_OF_RANGE", Relay OFF | Fault | "Over-voltage protection: relay off immediately." |
| 9 | (only if asked) Serial: `meter test force v mid` while charging, then `meter test off`. | FAULT "SENSOR_FAULT", Relay OFF | Sensor fault, values "--" | "Implausible sensor data never feeds the protections — it blocks charging instead." |
| 10 | Show the Cost tab. | — | Month-to-date EV energy, EGP per tariff bracket | "Egyptian tiered tariff, bracket warnings." |

Before the demo: phone hotspot "OPPO Reno15" ON, power the box, app Settings → Connection → **Local**,
Host = the board's IP (10.228.100.99 at rehearsal; check with serial `ip` if the hotspot reassigns it).
Use local mode: the cloud sync over the hotspot's mobile data was unreliable at rehearsal (HTTP -1).
Wait for the app dashboard to go live before starting. During the 60 s window don't press app STOP
unless you mean to (it ends the session).
Fallback: app not connecting → TFT + card START/STOP alone show the full flow.

## Known issues & next steps (for the slides)

**CT measurement noise (current reads ≈ 4–6 A with no load)**
- Found so far: not Wi-Fi (identical with radio off / AP / traffic / TX power 2–19.5 dBm); not ADC
  crosstalk (identical when sampling GPIO34 alone); not the 5 V adapter alone. A steady high-frequency
  tone (±80 mV) on the CT node. Loose GND, then a shared 3.3 V feed with the RFID reader were
  found and fixed; the remaining tone points to the shared supply/ground of two supplies (USB + 5 V
  adapter) with the ZMPT side contributing.
- Fix plan: star ground and separate sensor supply wiring, short twisted CT leads, then re-measure;
  on the PCB: RC filter at the ADC pins and a dedicated analog reference/ground.

**Current calibration pending** — CT factor is the nominal 100 A/V. Calibrate with the VA-Protector /
a clamp meter on a known resistive load (factor = 100 × reference / displayed).

**House load management** — logic implemented and tested (pause > limit for 5 windows, resume below
limit − 16 A − 4 A for 60 s, 2-min switch interval, CT-unavailable handling; 20 host + 16 bench checks).
There is **no house CT** (user-confirmed 2026-10-27: the box has only the EV-line SCT-013-100). Since Run 4 the default build (`HOUSE_CT_INSTALLED=0`) reports load management `DISABLED`; it only runs on the simulated house reading (`house sim <A>`).

**Box hardware before any real charging** — 2 A coil fuse, protective earth, correct wire colours
(L brown / N blue / PE green-yellow), fixed module mounting (relay, ZMPT), then insulation check.

**Future work** — Mode 3 / Control Pilot (IEC 61851), RCD Type B or 6 mA DC detection, welded-contact
detection (auxiliary contact), charging-current modulation, 3-phase, dedicated metering IC, OCPP 1.6J,
custom PCB, certification.
