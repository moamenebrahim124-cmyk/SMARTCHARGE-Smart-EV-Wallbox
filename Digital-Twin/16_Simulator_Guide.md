# Simulator Guide

The Simulator (`smartcharge/lib/simulator/`) is a virtual wallbox inside the app. It never talks to the ESP32: it accepts only SIM-origin commands (REAL-origin → `UNSUPPORTED`), every frame carries origin `SIM`, and every screen shows `SIMULATION MODE — NO REAL HARDWARE CONTROL`. Physical commands with SIM origin are rejected by the app's `PhysicalCommandGate` and by the backend (403). It is deterministic: seeded random numbers (`SimConfig.seed`) and a virtual clock (1×–60×).

Open it: Settings → Connection → Simulator (or the Demo screen).

## Required scenarios and how they are verified
| Scenario | How to run it | Expected | Test (SIM verified) |
|---|---|---|---|
| Normal charging | preset *Normal 16 A / 20 A* | ≈ 3.6 kW at 16 A, energy integrates | `virtual_wallbox_test`: "16 A at ≈230 V …", "every preset starts a session …" |
| RFID authorization | virtual card valid / invalid | READY with authId / denied; auth expires 90 s | "card flow …", "unknown card is denied …" |
| No load | vehicle target reached | no current → COMPLETED after 20 s | "vehicle target reached → no current → COMPLETED" |
| Overcurrent | Abnormal → *Overcurrent spike (24 A)* | FAULT after > 2 s | "overcurrent spike above the 20 A limit trips" |
| Voltage abnormalities | presets *Low evening voltage*, *Egypt dip < 195 V*, *brownout*, *surge on restore (265 V)* | ~200 V charges; < 195 V for 10 s pauses and resumes; surge → over-voltage fault | "low evening voltage …", "dip < 195 V …", "every preset …" |
| Single-sensor failure | Abnormal → *Voltage sensor disconnected* / *Current sensor fault* | faulty channel null, the other stays visible, power null, charging blocked | `sensor_validity_test` (2 tests) |
| Grid loss | preset *Egypt power outage* / cut grid | GRID_OFF, no auto-resume | "grid loss ends the session …" |
| Communication loss | preset *Telemetry loss* / lose link | session continues locally, remote START refused, STOP accepted, card stop works | "link loss …", "Run 7: remote STOP accepted …" |
| Contactor fault | Abnormal → *Contactor feedback fault* | FAULT, contactor open | "blocking fault trips the session to FAULT …" |
| Welded contactor | Abnormal → *Welded contactor (current while open)*, then STOP | current keeps flowing after STOP → `CONTACTOR_WELDED` after 5 s (same rule as firmware), FAULT, START blocked | `compliance_test` "current keeps flowing after STOP …" |
| RFID granted / denied | virtual card valid / unknown | READY / denied | "card flow …", "unknown card is denied …" |
| Isolation | — | no path from simulator/assistant/demo to ESP32 or cloud services | `sim_isolation_test`, `assistant_isolation_test` |

All synthetic numbers are labelled `SIMULATED`; the assistant only reads Simulator snapshots through `sim_bridge.dart` and cannot reach real telemetry or commands.
