# Edge-AI features, sampling and the ADC phase-skew note

> **Run 4 hardware correction (user-confirmed):** the box has ONE current sensor, SCT-013-100 "100A/1V" on the EV line (GPIO34). `i_house` exists only in SIM data (public/modeled datasets, Simulator); REAL frames carry no house value (NaN) and the shipped model v2 is EV-only (rules run with `house_rules=False`, OVER_LIMIT is SIM-only).

Single definition: `firmware/smartcharge_wallbox/src/anomaly/AnomalyFeatures.cpp`.
Python mirror: `training/features.py`. Parity: `tests/test_parity.py` (tolerance
`|c - py| <= 1e-3 + 1e-4·|py|`, C keeps float32 frames/features, Python float64).

## From metering windows to 1 s frames

The firmware's metering task (core 0) samples V, I_ev and I_house at 4 kHz for
200 ms windows (800 samples, `cfg::kWindowSamples`) and computes RMS / P / PF with
the existing `PowerCalculator` (reused, unchanged). About four windows arrive per
second (200 ms + 40 ms pause). The anomaly task (core 1) aggregates them per second:

| frame field | definition |
|---|---|
| `v`, `i_ev`, `i_house` | √(mean of the window RMS²) over the valid windows of that second |
| `p` | mean of window active power (EV channel) |
| `s` | mean of window Vrms·Irms (EV channel) |
| `valid` | ≥ 1 valid window in that second |
| `saturated` | a window was invalid with a CLIPPING channel status |
| `contactor` | contactor commanded ON (`WallboxController::contactorCommanded()`) |

The training data is defined directly at this 1 s level (UCI 1-minute values are
linearly interpolated to 1 s between minute centres; see `build_dataset.py`).

## Features

| feature | window | definition |
|---|---|---|
| `v, i_ev, i_house, p, s, contactor` | 1 s | frame values |
| `pf` | 1 s | `p / s` if `s > 1 VA`, else 0 |
| `std_i10`, `range_i10` | last 10 frames, valid only, ≥ 5 | population std, max − min of I_ev |
| `vstd10` | 10 | population std of V |
| `slope_vi10` | 10 | `cov(V, I_ev) / var(I_ev)` if `var(I_ev) ≥ 1 A²`, else 0 [V/A] |
| `rstd_i10` | 10 | std of I_ev after removing its least-squares linear trend [A] |
| `itrend60` | last 60 frames, valid and I_ev > 2 A, ≥ 30 | least-squares slope of I_ev [A/min] |
| `under_load` | — | valid, contactor ON, I_ev > 2 A, `ready10` |

ML input (4): `rstd_i10, slope_vi10, vstd10, itrend60` → signed log compression
`u = sign(x)·ln(1 + |x|/s0)` → standardisation → clip ±20. The ML path is scored only
after 12 s under load (ramp-up), and `itrend60` only after 60 s under load.

`rstd_i10` replaced raw `std_i10` as ML input after the first evaluation: every false
alarm on held-out data was at the start of the normal CC-CV taper, where the current
falls fast but smoothly. The spec's `std_i10` / `range_i10` are still computed, used by
the baseline rules and sent in telemetry.

## Sequential ADC sampling → phase skew → PF error

The ESP32 ADC1 converts one channel at a time. In `MeasurementEngine::run()` every
sample reads V, then I_ev (`analogReadMilliVolts`; Run 4: the box has NO house CT, so
GPIO36 / I_house is not sampled in the default build). I_ev is therefore
sampled one conversion time `τ` after V, which looks like an extra phase
shift `φ = 2π·50 Hz·τ` between V and I.

* `τ` was **not measured** on this board. The dataset assumes `τ = 33 µs`
  (`common.ADC_CHANNEL_SKEW_US`) → `φ ≈ 0.59°`.
* Effect on PF: `PF_meas = cos(acos(PF) + φ)`. At PF 0.99 → ≈ 0.989 (−0.1 %); at PF 0.80
  → ≈ 0.794 (−0.8 %). The dataset applies this to the measured PF.
* Larger and unmodelled: the ZMPT101B and SCT-013 phase shifts and the uncalibrated
  gains. **PF accuracy is limited by sequential ADC sampling and uncalibrated sensors.**
* PF is not an ML input; the detector does not depend on it. Correction would be a
  per-channel fractional-sample delay compensation after calibration (Phase I step 1).
