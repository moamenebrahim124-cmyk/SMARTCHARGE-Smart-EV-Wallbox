# Calibration Report — WB-001, firmware 1.6.0 (2026-11-17)

Tags: **HW** Hardware verified · **SW** Software verified · **PENDING** Pending physical validation.
Procedure: `07_Sensor_Calibration_Guide.md`. Every calibration write was approved by the owner, command by command.

## 1. Device configuration (read back from the device, `cal ?` / `meter`)
| Item | Value | Provenance | Tag |
|---|---|---|---|
| Voltage factor | **840.2** | `REFERENCE` (VA-Protector display, 222 V) | HW |
| CT model | SCT-013-100 "100A/1V", nominal 100 A/V | `NOMINAL` (datasheet, not calibrated) | HW (config) |
| Current calibration | none | **PENDING** — needs a known resistive load + clamp meter | PENDING |
| Current cut-off (no-load) | **1.0 A** (persistence 3 windows) | user decision; accepted limitation | HW |
| No-AC threshold | 100 V (default) | default | SW |
| Measured noise floors | V 7.71 mV, I 7.43 mV RMS (`cal noise 60`) | measured | HW |

## 2. Voltage — HW verified
- Pin limits with mains on (5 readings): min 1380–1384 mV, max 2145–2181 mV, mean 1769–1773 mV — inside the guard limits (150 / 3100 / 1400–1950 mV).
- Factor = 222 V ÷ 0.26421 V pin RMS (average of 7) = **840.2**.
- Verification: 221.23 / 222.61 / 223.01 / 222.39 / 221.98 V = −0.35 … +0.45 % → **5/5 within ±1 %**.
- Limitation: the reference is the VA-Protector display, not a lab True-RMS meter.
- Evidence: `firmware/test_results/mains_checkpoint_20261117/` (`cal_v.txt`, `post_cal_verify.txt`).

## 3. Current — PENDING
- Not calibrated: no reference-load test has been done. Readings use the CT's nominal 100 A/V.
- Resolution: 1 A ≈ 10 mV RMS at the pin; readings below ~1–2 A are dominated by noise.
- Idle behaviour at the 1.0 A cut-off (no load, contactor open): 3.3 % (laptop on charger) to 12.4 % (laptop on battery) of filtered readings show 1.0–3.2 A — `firmware/test_results/idle_battery_20261117/SUMMARY.md`. Not caused by the USB ground loop.
- Next step (owner): known resistive load (e.g. 2 kW heater ≈ 8.7 A) + clamp meter on the same conductor → guarded `cal i1 ref <A>` (only with explicit approval) → validation table §7 of the calibration guide.

## 4. Noise history (CT pin, no load)
| Date / condition | CT pin noise | Result |
|---|---|---|
| 2026-10-19, good ground | 2.5–4.7 mV RMS | — |
| 2026-11-17 before rewiring | ≈ 84–106 mV RMS | ghost 8–11 A |
| after rewiring (mains off) | 6–7 mV RMS | 0.00 A |
| mains cord plugged in, CT lead next to it | 15–20 mV RMS | 1.4–3.0 A |
| after CT lead reroute (18:48) | 5.9–12.4 mV (avg 8.1) | NO_LOAD |
| 5-min soak, laptop on battery (20:59) | 7.8 / 11.1 / 36.8 mV (min/avg/max) | 12.4 % of readings > 1.0 A |

## 5. What is not claimed
No current accuracy figure, no power or energy accuracy figure, and no claim about the contactor or the relay under load. Those need the reference-load and contactor tests (`00_FINAL_DELIVERY_REPORT.md` §3).
