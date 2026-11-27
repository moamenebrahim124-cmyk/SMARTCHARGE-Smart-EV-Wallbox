# False voltage without mains — measurements and fix (fw 1.7.1), 2026-11-28

Setup (owner): ESP32 on laptop USB; separate 5 V adapter powers relay module, TFT and ZMPT101B, GND common
with the ESP32; 230 V side NOT connected. The ~120 V reading disappears when the 5 V adapter is switched off.

## 1. Measurements on GPIO35 (real ESP32, no mains)
| Capture | fw | Laptop | Pin mean | Pin min / max | AC RMS (bias removed per window) | Noise × 840.2 | Dominant f | fw frequency | State |
|---|---|---|---|---|---|---|---|---|---|
| 00:21 noise capture | 1.7.0 | charger (assumed) | — | — | 118.8 mV (windows up to 146.5 mV) | 99.9 V (up to 123 V) | — | null | some windows `OK` → **shown as ~120 V** |
| 00:44 `vcap_charger_fw170` | 1.7.0 | charger (assumed) | 1772.9 mV | 1530 / 2062 mV | 97.2 mV (max 103.2) | 81.6 V (max 86.7) | — | null | NO_AC (just below 100 V) |
| 01:29 `vcap_setup_now_fw171` | **1.7.1** | charger (before the owner unplugged it) | 1771.6 mV | 1264 / 2147 mV | 245.2 mV (max 250.6) | 206 V (max 211) | **100.0 Hz (56 % of AC power)** | null | **NO_AC (NO_50HZ) → 0 V** |
| 01:31 `vcap_battery_fw171` | **1.7.1** | **battery** (owner) | 1772.3 mV | 1543 / 1965 mV | **84.4 mV** (max 93.8) | 71 V (max 79) | **100.7 Hz (34 %)** | null | **NO_AC → 0 V** |

## 2. Root cause
| Candidate | Verdict | Evidence |
|---|---|---|
| DC bias not removed | **No** | `PowerCalculator` subtracts each window's measured mean; pin mean 1771–1773 mV, AC RMS is computed after removal |
| Fixed / old bias constant | **No** | `AdcChannel::read()` returns raw mV × factor; no bias constant anywhere in the voltage path |
| Noise × calibration factor | **Yes (amplifier)** | 97–262 mV of pin noise × 840.2 V/V = 82–220 V |
| Adapter ripple | **Yes (source)** | dominant 100 Hz (full-wave-rectified mains ripple) on the ZMPT supply; disappears with the adapter off (owner) |
| Ground loop laptop ↔ adapter | **Yes (multiplier ~2.9×)** | same setup 2 min apart: laptop on charger 245 mV → on battery 84 mV RMS; 100 Hz stays dominant on battery |
| **Software gap** | **Yes (why it was shown)** | fw ≤ 1.7.0: only "< 100 V = NO_AC"; 100–150 V windows had **no frequency check** and were reported as a measured voltage |

## 3. Fix (fw 1.7.1)
Mains present only if RMS ≥ 150 V AND ≥ 7 rising 50 Hz zero crossings AND 47–53 Hz AND all rising crossings ≈
accepted periods (rejects 100 Hz ripple) AND crest factor 1.2–1.8 (sine). Otherwise NO_AC: 0 V, frequency null,
grid absent ("No AC" on TFT and app), 0 W (no energy, no cost), START refused, coil interlock refuses turn-on.
Noise-equivalent volts kept only as diagnostic `sensors.detail.voltage.noiseEquivalentV` + `mains` reason.

## 5. On the real ESP32 (fw 1.7.1 relay-OFF, sha256 3049f1aa…)
Flash: 4 regions verified; settings unchanged (93/93 NVS entries). Boot: `[relay] init GPIO12 driven LOW`, `fw 1.7.1`,
`RELAY … HW DISABLED`; `[meter] V … state NO_AC … 262 mV rms -> 220 V` followed by
`NO AC (mains check: NO_50HZ): the value above is pin noise x factor, reported as 0 V`; `[stat] … V=0.0`;
`GRID_LOST`; `[ui] screen NO_GRID` (TFT text now "No AC - no mains"). **Owner confirmed (2026-11-28): TFT and app both show "No AC".**

## 6. Hardware recommendation (from these numbers)
1. **Adapter ripple (100 Hz) on the ZMPT supply** — filter the ZMPT101B VCC locally: 10 Ω series + 100 µF electrolytic
   + 100 nF ceramic to GND at the module pins (or feed it from a small 5 V LDO / the same clean rail as the ESP32), or replace
   the adapter with a low-ripple one (≤ 20–50 mV p-p, e.g. a certified switch-mode module with output LC filter).
2. **Ground loop laptop ↔ adapter (×2.9)** — one star ground at the ESP32 GND for adapter, ZMPT, CT and bias returns; during
   bench work run the laptop on battery or use a USB isolator; in operation power the ESP32 from the same supply (no laptop).
3. **At the ADC pin** — 1 kΩ + 100 nF to GND at GPIO35 (and GPIO34): ~1.6 kHz low-pass, removes switching hash without
   affecting 50 Hz; keep the 10 µF + 100 nF on the bias node.
4. Re-measure with `python firmware/tools/v_channel_capture.py --label after_fix` (mains off): target < 10 mV RMS on GPIO35
   (< 8 V-equivalent) and `python firmware/tools/noise_capture.py` for the CT (≤ 4 mV).
The software now reports No AC whatever the noise level; the hardware fix is still needed for clean current readings and
for the welded-contactor rule (CT noise also follows this supply/ground problem).
