# Sensor Calibration & Validation Guide — دليل معايرة الحساسات

Firmware **1.6.0** (2026-11-17). Applies to the real-ADC build (`METER_BACKEND=METER_ADC`).

> ⚠️ **السلامة أولاً (Safety first).** كل توصيل أو فك للأسلاك يتم بعد فصل الـ **RCCB (2P) وشيل الفيشة من الحيطة** ومتأكد بالـ multimeter (الـ MCB لوحده 1P ومش كفاية) (*test before touch*). شخص تاني موجود. الـ MCB C25 (1P) والـ RCCB 30 mA (2P) والـ VA-Protector هي الحماية الحقيقية — الـ firmware *software only*. الـ ESP32 لا يلمس الـ mains أبدًا؛ الـ ZMPT101B والـ SCT-013 معزولين.

## 1. Hardware facts (verified)

| | Voltage (الجهد) | Current (التيار) |
|---|---|---|
| Sensor | ZMPT101B | **SCT-013-100 "100A/1V"** — voltage output, **internal burden** |
| Pin | GPIO35 (ADC1) | GPIO34 (ADC1) |
| Bias (midpoint) | ≈ 1.72 V (bench DC, mains off, 2026-11-17) | 3V3 → 10k/10k + 10 µF ≈ 1.65 V (bench 1.64 V) |
| Factor today | **869.1 V/V — STALE (F8)**: ZMPT trimpot/wiring changed after 2026-10-20 → app read ≈ 300 V vs 221 V reference | 100 A/V nominal (uncalibrated) |
| Signal | ≈ 260 mV RMS at 226 V (2026-10-19 logs) | 16–20 A = 0.16–0.20 V RMS = 0.45–0.57 V p-p |

Only one current sensor (EV line). **No house sensor** (GPIO36 unused in the default build).

ADC processing: 12-bit, 11 dB, `analogReadMilliVolts` (eFuse calibration), 4 kHz, 800 samples / 200 ms window, 5-point median despike, per-window mean (offset) removal, time-weighted RMS. Current: median of 3 windows + persistence (3 windows above the cut-off).

## 2. What each reading means (per channel)

A fault in one sensor no longer hides the other (F1). Each channel has its own state:

| State | Meaning (EN) | المعنى | Value shown |
|---|---|---|---|
| `OK` | valid | قراءة سليمة | value |
| `NO_AC` | voltage below the **no-AC threshold** — no supply at the sensor | لا يوجد جهد متردد | 0 V, labelled NO AC |
| `NO_LOAD` | current below the **noise cut-off** | لا يوجد حمل | 0 A, labelled NO LOAD |
| `FLAT_AT_RAIL` | no AC and the mean sits at 0 V / 3.3 V → sensor **disconnected/shorted** | الحساس غالبًا مفصول | null + fault after ~2 s |
| `MIDPOINT_OUT_OF_RANGE` | bias mean outside 1400–1950 mV | نقطة المنتصف خارج النطاق | null |
| `CLIPPING` | min ≤ 150 mV or max ≥ 3100 mV | تشبع | null |
| `FLAT_SIGNAL` | current input stuck at the bias with no noise | إشارة ثابتة | null |
| `FREQ_OUT_OF_RANGE` | voltage present but outside 47–53 Hz | التردد خارج النطاق | null (voltage only) |
| `NOT_CALIBRATED` | no factor | غير معاير | null |
| device offline | no telemetry | الجهاز غير متصل | "OFFLINE", never 0 |

Power, PF and energy are computed **only when both channels are valid**; otherwise `null`. 8 consecutive invalid windows (~2 s) raise `VOLTAGE_SENSOR` / `CURRENT_SENSOR` and the aggregate `SENSOR_FAULT` (blocks charging, relay OFF) — F6.

## 3. Thresholds (configurable, NVS `sensorcal`)

| Threshold | Default | Source of the default | Serial |
|---|---|---|---|
| No-AC voltage | **100 V** | mains-off ghost on 2026-11-17: 41–53 V (61 mV × 869.1); default ≈ 1.9×; stays below the 150 V grid-present threshold, so it never changes a charging decision | `cal thr noac <V>` (0–149) |
| Current noise cut-off | **0.4 A** (= 4 mV RMS at 100 A/V) | quiet-ground idle noise 2.5–4.7 mV (`sensor_vcal_noise_60s.log`, `sensor_after_gnd_fix.log`, 2026-10-19). Old 0.3 A was tuned at 50 A/V (F4) | `cal thr inoise <A>` (0–3) |
| reset both | — | — | `cal thr default` |

**Important:** the cut-off cannot hide the current noise floors seen since 2026-10-20 (44–47 mV = 4.5 A; **~84 mV ≈ 8 A on 2026-11-17 with mains off**). That is a grounding/wiring problem (F9). Fix first (star ground at the ESP32 GND, short/shielded CT lead, keep CT/ZMPT leads away from the TFT bus and the 5 V adapter leads), then measure with `cal noise` and set the cut-off to the suggested 3× value.

Accuracy limit: **1 A = 10 mV RMS at the pin** (100 A/V). Below ~1 A (and near any measured noise floor) current is not reliable.

## 4. Commands (serial 115200, COM7)

Read-only (safe at any time): `status` · `meter` · `cal ?` · `cal thr` · `cal ct`

`meter` / `cal ?` now prints per channel: raw status, per-channel state, min/max/mean, **pin AC RMS (mV)** and the resulting V/A, factor and provenance (`REFERENCE` / `REFERENCE_UNVERIFIED` / `NOMINAL`), the active CT model and scale, thresholds, and "voltage calibration: PENDING PHYSICAL VERIFICATION" while the voltage factor was not set by the guarded command.

Writes (only at the checkpoints below):
| Command | Effect | Guards |
|---|---|---|
| `cal noise [s]` | captures idle noise for 2–120 s, prints suggestions, stores the measured floor (`vnoise`/`inoise`) — does **not** change thresholds | V floor skipped if mains is present |
| `cal v <factor>` | voltage factor (V per V RMS at the pin) | refused if min ≤ 150 mV, max ≥ 3100 mV, mean ∉ 1400–1950 mV, pin AC < 100 mV, factor ∉ 200–3000 |
| `cal v ref <V_ref>` | factor = V_ref ÷ V_pin_rms of the latest window | same |
| `cal i1 <factor>` / `cal i1 ref <A_ref>` | current factor | min/max/mean as above, pin AC ≥ 20 mV (≥ 2 A), factor within ±50 % of the CT nominal |
| `cal ct reset` | CT model back to **SCT-013-100** (F7). A reference i1 factor still overrides the nominal | — |

**Correction (raw NVS dump 2026-11-17):** the device's NVS holds `ct = SCT-013-030`; `status` on the Oct 20 firmware showed SCT-013-100 only because that firmware ignores the stored key. With firmware 1.6.0 the stored model is applied (30 A/V) until `cal ct reset` is run (needs the owner's approval).

## 5. Procedure A — voltage (needs the user: mains checkpoint)

1. Read-only check (mains off): `status`, `meter`. Note the ghost values.
2. **STOP — user action:** with mains OFF, the user wires and checks; connects mains **with no load**; energizes; reads the reference voltage **V_ref** on the VA-Protector / True-RMS meter.
3. `meter` → verify on the V line: **min > 150 mV, max < 3100 mV, mean 1400–1950 mV**. If not: adjust the ZMPT trimpot (mains off first!) until there is no clipping.
4. Compute `factor = V_ref ÷ V_pin_rms` (V_pin_rms = the "ac … mV rms" value ÷ 1000) and send `cal v <factor>` — or `cal v ref <V_ref>`.
5. `meter` again: displayed voltage within **±1 %** of V_ref. Repeat 3 readings 10 s apart.
6. User disconnects mains.

## 6. Procedure B — current (needs the user: known-load checkpoint)

Prerequisite: idle noise acceptable (`cal noise` with no load: I suggestion ≤ ~1 A).
1. **STOP — user action:** resistive known load (e.g. 2 kW heater ≈ 8.7 A), reference clamp meter on the same conductor. Relay/contactor operation needs the owner's separate approval.
2. `meter` → I_car min/max/mean inside limits, ac ≥ 20 mV.
3. `cal i1 ref <A_ref>` (or `cal i1 <100 × A_ref ÷ A_fw>`).
4. Verify at the load and later at 16 A / 20 A with the car.

## 7. Validation & acceptance criteria (repeatable)

| # | Test | Accept |
|---|---|---|
| V1 | Mains off, `meter` | V state `NO_AC` (or `FLAT…` only if disconnected); voltage value 0 / NO AC, never a ghost voltage as OK |
| V2 | Mains on, no load | V within ±1 % of True-RMS reference (3 readings); f 49.8–50.2 Hz |
| V3 | Unplug ZMPT output (mains off when touching) | V → `FLAT_AT_RAIL` or `MIDPOINT_OUT_OF_RANGE`; **current still shown**; `VOLTAGE_SENSOR` fault after ~2 s |
| I1 | No load, 60 s `cal noise` | I noise ≤ 1 A equivalent; displayed current `NO_LOAD` |
| I2 | Known resistive load | I within ±2 % of clamp meter |
| I3 | EV at 16 A and 20 A | ±2 %; PF ≈ 0.95–1.0 |
| I4 | Unplug CT jack | I → invalid (`FLAT_SIGNAL`/`MIDPOINT…`), **voltage still shown**, `CURRENT_SENSOR` fault |
| C1 | `cal v 50` / `cal v` with mains off | refused (guard) — factor unchanged |

## 8a. Thresholds set on the device (2026-11-17, user-approved)
After the F9 rewiring: idle current noise 106 → ~6-7 mV RMS (`cal noise 60`: 7.43 mV avg, single windows up to 21.7 mV). `cal thr inoise 1.0` set → current reads NO_LOAD / 0.00 A at idle (10 meter + 60 s log). No-AC left at the 100 V default (V noise 7.7 mV ≈ 6.7 V). Evidence: `firmware/test_results/after_rewire_20261117/`. Consequence: currents < 1.0 A read 0 A; a session completes when the taper drops below 1.0 A.

## 8b. Voltage calibrated (2026-11-17, mains checkpoint, user reference 222 V)
`cal v 840.2` (guarded, was 869.1) → 5/5 meter readings within ±1 % (−0.35 … +0.45 %). Provenance REFERENCE. RFID GRANTED/DENIED verified with the grid present. **New finding:** after the mains connection the current shows a 1.4–3.0 A ghost with mains on and still 1.5–2.1 A after mains off (pin noise ~15 mV vs ~6 mV before) — caused by the plugged-in mains cord coupling into the CT lead (0.00 A again with the plug fully removed); fixed by rerouting the CT lead (plug in, socket on, no load → 0.00 A); current calibration still pending. Evidence: `firmware/test_results/mains_checkpoint_20261117/SUMMARY.md`.

## 8. Status (2026-11-17)
- Software: ✅ ready (per-channel validity, thresholds, guards, noise capture, provenance in telemetry/app).
- Voltage calibration: 🔧 **pending physical verification** (stale 869.1, F8). Not changed in code or defaults.
- Current calibration: 🔧 pending known-load test; **blocked in practice by the current noise floor (F9)** until the wiring is improved.
- The new firmware is compiled, **not flashed** (see `02_Firmware/FLASH.md`).
