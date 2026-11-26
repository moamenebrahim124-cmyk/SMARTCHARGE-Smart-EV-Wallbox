# Wiring & Safety — actual verified design (2026-11-17)

Supersedes the sensor lines in `Edge AI/Run1_Simulator_DigitalTwin.md` and `Run3_Anomaly_EdgeAI.md` (F10: they listed an SCT-013-050 and a house CT on GPIO36 — both wrong; correction notes added in place).

## Power path
```mermaid
flowchart LR
  MAINS["230 V single phase, 50 Hz"] --> MCB["MCB bticino FA811C25 · 1P C25"] --> RCCB["RCCB A60L · 2P 63 A 30 mA"] --> VAP["VA-Protector OC 22 A · OV 250 V · UV 190 V"]
  VAP --> K["Contactor main contacts"] --> OUT["Outlet → Mode-2 portable charger (16/20 A set by hand)"]
  RELAY["Relay module (5 V, low-trigger)"] -->|coil circuit ONLY| KCOIL["Contactor coil"]
  ESP["ESP32 GPIO12 → 1 kΩ → BC547 (10 kΩ base-GND)"] --> RELAY
  VAP -.-> ZMPT["ZMPT101B (isolated) → GPIO35"]
  OUT -.- CT["SCT-013-100 100A/1V clamp on ONE conductor → GPIO34"]
```
- Relay drives the **contactor coil only**; the contactor switches the charging circuit. The MCB is never bypassed. HV and LV wiring stay separated.
- GPIO12 is a strapping pin: LOW at reset (10 kΩ pull-down), relay OFF at boot (verified 5× EN + 2× power cycle, Oct 2026). Default build `RELAY_HW_DISABLED=1` holds it LOW permanently.
- Software supervision (OV/UV/OC/sensor faults) is **not** a certified protective function.

## ESP32 GPIO map (unchanged; TFT/RFID untouched)
| Function | GPIO |
|---|---|
| TFT RST/CS/RS/WR/RD | 32/33/15/4/2 · D0–D7 21,13,26,25,17,16,27,14 |
| RFID MFRC522 SS/SCK/MOSI/MISO/RST | 5/18/23/19/22 |
| Relay (via BC547) | 12 |
| Voltage ZMPT101B | 35 (ADC1) |
| EV current SCT-013-100 "100A/1V" (internal burden, no external burden) | 34 (ADC1) |
| spare (no house CT) | 36 |

## Sensor conditioning
- CT bias: 3V3 → 10 kΩ / 10 kΩ + 10 µF → ≈ 1.65 V (bench 1.64 V on 2026-11-17).
- ZMPT bias ≈ 1.72 V (bench, mains off). 3V3 rail 3.31 V under load (TFT + RFID active).
- **Noise (F9):** idle CT pin noise 2.5–4.7 mV RMS (good ground, 2026-10-19) → 44–47 mV (2026-10-20) → ≈ 84 mV with mains off (2026-11-17, ghost ≈ 8 A). Recommended (user's decision, mains OFF): star ground at the ESP32 GND for sensor, bias divider and adapter returns; short twisted/shielded CT and ZMPT leads routed away from the TFT data bus and the 5 V adapter wiring; 10 µF + 100 nF at each bias node; re-measure with `cal noise`.

## Safety rules (carry forward)
Mains work only after the safe isolation procedure below (2P RCCB OFF **and** plug removed) and verified dead, a second person present. Never energize the contactor without a separate approved test plan. No eFuse changes. No GPIO changes without a proven conflict and approval.

## Measurement wiring requirements (verified 2026-11-17)
- **Current-sensor lead routing — Hardware verified.** The SCT-013 lead (and its bias/ground) must run on a separate path, away from the mains supply cord and other mains conductors; twisted or shielded, shield grounded at the ESP32 end only. With the lead next to the plugged-in cord the idle current read 1.4–3.0 A (pin ≈ 15–20 mV); after rerouting, 0.00 A / NO_LOAD (pin avg 8.1 mV). Evidence: `firmware/test_results/mains_checkpoint_20261117/SUMMARY.md`, `after_reroute_20261117/SUMMARY.md`.
- **Plug-in coupling.** A cord that is plugged in stays connected to the house wiring even when the socket switch is off (single-pole switch) — it still couples 50 Hz into the sensor wiring.
- **Laptop USB / ground loop.** Every `meter` reading must state whether the laptop was on battery. Measured on 2026-11-17: before the rewiring, battery did NOT reduce the current noise (charger 92 mV vs battery 106 mV RMS — the source was inside the box); after the rewiring, charger 6.2 mV vs battery 6.4 mV RMS (no measurable difference). The 5-minute soak (3.3 % short 1–2 A spikes) was on the charger and has not yet been repeated on battery.

## Safety notes for work inside the box
- Work inside the box **only with the plug fully removed from the socket** — switching the socket off is not enough.
- See "Protection devices" below: the MCB is **1P** (switches L only) — opening it alone does **not** isolate the box.
- Second person present for any mains work; test before touch.

## Protection devices — Hardware verified (photo, 2026-11-17)
| Device | Model | Poles | Rating | Function |
|---|---|---|---|---|
| MCB | bticino FA811C25 | **1P** — switches L only | C-curve, 25 A, 230/400 V | overcurrent / short-circuit protection |
| RCCB | A60L | **2P** — switches L and N | 63 A, 30 mA residual current | double-pole isolation + 30 mA earth-leakage protection |

The RCCB rating (63 A) is its switching/through-current rating; the circuit's overcurrent protection is the C25 MCB. The RCCB type (AC / A) was not recorded from the photo.

**Safe isolation procedure (before working inside the box):**
1. Switch **OFF the 2P RCCB** (isolates L and N).
2. **Remove the plug** from the wall socket.
3. Verify absence of voltage with a meter (test before touch); second person present.

The 1P MCB alone is **not** sufficient isolation — it leaves the neutral connected.

**Conductor rating — PENDING physical verification:** every conductor in the protected circuit must be rated for at least 25 A (C25 MCB). The conductor size has not been verified yet.

## Welded-contactor detection (firmware, 2026-11-17 — SW + SIM verified, on device PENDING)
No auxiliary contact exists, so a welded contactor is detected only as **current while the contactor is commanded OPEN**: > 4.0 A (≥ 2× cut-off) for 5 s, judged 3 s after opening → `CONTACTOR_WELDED`, blocking, latched, relay forced OFF. Threshold above every idle reading measured (max 3.68 A raw). It cannot open a welded contact — the response is to **switch off the 2P RCCB and remove the plug**, then inspect. Compiled into the new build; not flashed.
