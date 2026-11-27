#pragma once
// CT noise-floor handling — pure C++ (no Arduino), host-tested in
// test/test_ct_noise. Active only with CT_NOISE_FILTER=1 (config.h).
//
// Problem (bench, 2026-11-27): with nothing connected the SCT-013-100 channel
// shows 24 mV RMS of pin noise = 2.4 A at 100 A/V, peaks to ~8.9 A. The plain
// cut-off (1.0 A) cannot hide that, so a ghost current is shown as "measured"
// and can trip the welded-contactor rule.
//
// Three measures, all documented and reversible:
//  1. RMS over WHOLE mains cycles. The 800-sample window (200 ms) is cut to the
//     largest integer number of periods of the last measured frequency (default
//     50 Hz). DC removal (per-window mean) and RMS over an integer number of
//     cycles have no leakage from a partial cycle.
//  2. Boot auto-zero. While the coil is guaranteed OFF after a reset (the 30 s
//     minimum OFF time), the first kBootWindows valid windows give
//       - the DC offset of the CT bias (mV)  -> reference; a later window mean
//         further than kBiasDriftMv from it is reported as bias drift;
//       - the noise floor (quadratic mean of the window RMS, A).
//     A capture whose noise is above kBootNoiseMaxA is REJECTED (a real current
//     may have been flowing, e.g. a welded contactor): no correction is applied.
//  3. Noise subtraction + deadband. Uncorrelated noise adds in quadrature:
//       I_meas² = I_true² + I_noise²  ->  I = sqrt(max(0, I_meas² − I_noise²)).
//     A corrected value below the deadband
//       deadband = max(cutoffA, kDeadbandFactor × I_noise)
//     is reported as BELOW_NOISE_FLOOR: used as 0 A internally (no load) but
//     NEVER shown as a measured value (telemetry currentA = null).
//
// Limits: a real current below the deadband is not seen (with 2.4 A noise the
// deadband is ~3.6 A; EV charging is 6–20 A). The measures do not fix wiring;
// the target is still < 4 mV RMS pin noise (firmware/tools/noise_capture.py).

#include <math.h>
#include <stdint.h>

namespace ctnf {

constexpr int kBootWindows = 20;          // ~5 s of windows at boot (coil OFF >= 30 s after reset)
constexpr float kBootNoiseMaxA = 3.0f;    // above this the boot capture is rejected
constexpr float kDeadbandFactor = 1.5f;   // deadband = factor x noise floor (>= cut-off)
constexpr float kBiasDriftMv = 60.0f;     // window mean vs boot offset

/// Samples covering the largest whole number of mains periods within the window.
/// tUs: sample times (µs, relative to sample 0). Returns n when the frequency is
/// not plausible or less than one full period fits.
inline int wholeCycleCount(const uint32_t* tUs, int n, float freqHz) {
  if (n < 2 || !(freqHz >= 40.0f && freqHz <= 70.0f)) return n;
  const double periodUs = 1e6 / freqHz;
  // Each sample stands for one sampling slot: n samples cover n slots.
  const double slotUs = (double)(tUs[n - 1] - tUs[0]) / (n - 1);
  const double spanUs = slotUs * n;
  const int cycles = (int)(spanUs / periodUs + 1e-9);
  if (cycles < 1) return n;
  const double endUs = tUs[0] + cycles * periodUs;  // keep samples with t < end
  int k = n;
  while (k > 1 && (double)tUs[k - 1] >= endUs - 1e-6) k--;
  return k;
}

enum class ZeroState : uint8_t { Collecting, Ok, RejectedHigh };

inline const char* wire(ZeroState s) {
  switch (s) {
    case ZeroState::Collecting: return "COLLECTING";
    case ZeroState::Ok: return "OK";
    case ZeroState::RejectedHigh: return "REJECTED_HIGH";
  }
  return "COLLECTING";
}

class BootZero {
 public:
  /// One valid window while the coil is OFF: CT pin mean (mV) and raw RMS (A).
  void add(float meanMv, float irmsA) {
    if (state_ != ZeroState::Collecting) return;
    if (!(irmsA >= 0) || isnan(meanMv)) return;
    sumMv_ += meanMv;
    sumI2_ += (double)irmsA * irmsA;
    if (irmsA > maxA_) maxA_ = irmsA;
    if (++n_ < kBootWindows) return;
    offsetMv_ = (float)(sumMv_ / n_);
    noiseA_ = (float)sqrt(sumI2_ / n_);
    state_ = noiseA_ > kBootNoiseMaxA ? ZeroState::RejectedHigh : ZeroState::Ok;
  }
  ZeroState state() const { return state_; }
  bool ok() const { return state_ == ZeroState::Ok; }
  float offsetMv() const { return offsetMv_; }
  /// Noise floor used for correction: 0 unless the capture is OK.
  float noiseA() const { return ok() ? noiseA_ : 0.0f; }
  float capturedNoiseA() const { return noiseA_; }
  float maxWindowA() const { return maxA_; }
  int windows() const { return n_; }
  bool biasDrift(float meanMv) const { return ok() && fabsf(meanMv - offsetMv_) > kBiasDriftMv; }

 private:
  ZeroState state_ = ZeroState::Collecting;
  int n_ = 0;
  double sumMv_ = 0, sumI2_ = 0;
  float offsetMv_ = NAN, noiseA_ = NAN, maxA_ = 0;
};

inline float deadbandA(float noiseA, float cutoffA) { return fmaxf(cutoffA, kDeadbandFactor * noiseA); }

struct Corrected {
  float a;          // value to use (0 when below the noise floor)
  bool belowFloor;  // true: not a measured value, never shown as one
};

/// Quadrature noise subtraction, then the deadband.
inline Corrected correct(float irmsA, float noiseA, float cutoffA) {
  if (!(irmsA >= 0)) return {0.0f, true};
  const float n = noiseA > 0 ? noiseA : 0.0f;
  const float c = sqrtf(fmaxf(0.0f, irmsA * irmsA - n * n));
  if (c < deadbandA(n, cutoffA)) return {0.0f, true};
  return {c, false};
}

}  // namespace ctnf
