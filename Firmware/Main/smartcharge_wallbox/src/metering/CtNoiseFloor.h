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
// v1.8.0 — statistical deadband with hysteresis (replaces the fixed 1.5 x factor):
//   From the boot capture of N idle windows (coil OFF, no load) the firmware keeps the
//   mean mu, the sample standard deviation sigma and the maximum of the per-window
//   RAW RMS (amps, before any correction). The gate compares the RAW window RMS:
//     floor          F     = max(cutoffA, mu + k * sigma, maxIdle)         (k default 4)
//     OFF threshold  T_off = F            (closes: a value below F is indistinguishable from idle noise)
//     ON  threshold  T_on  = F * (1 + hysteresis)                         (default 0.20)
//   The band sits ABOVE the noise, so idle noise can never hold the gate open.
//   Below T_on (or, once open, below T_off) the window is BELOW_NOISE_FLOOR: 0 A / 0 W
//   internally (no energy is accumulated), never shown as a measured value.
//   Rationale: for approximately normal window-to-window scatter, P(idle window > mu + 4 sigma)
//   ~ 3e-5; the maxIdle term covers non-normal tails seen during the capture itself.
//   k and the hysteresis are configurable (serial `cal gate <k> <hyst>`, NVS sensorcal/gk, gh).
//   The raw window RMS is preserved (telemetry sensors.detail.current.rawA); validity
//   (flat / midpoint / clipping = saturation) and overcurrent are decided outside the gate.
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
constexpr float kGateSigmaDefault = 4.0f; // T_on = mu + k sigma (v1.8.0)
constexpr float kGateHystDefault = 0.20f; // T_off = T_on (1 - hyst)
constexpr float kGateSigmaMin = 2.0f, kGateSigmaMax = 8.0f;
constexpr float kGateHystMin = 0.0f, kGateHystMax = 0.5f;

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
    sumI_ += irmsA;
    sumI2_ += (double)irmsA * irmsA;
    if (irmsA > maxA_) maxA_ = irmsA;
    if (++n_ < kBootWindows) return;
    offsetMv_ = (float)(sumMv_ / n_);
    noiseA_ = (float)sqrt(sumI2_ / n_);
    meanA_ = (float)(sumI_ / n_);
    const double var = (sumI2_ - sumI_ * sumI_ / n_) / (n_ - 1);  // sample variance
    sigmaA_ = (float)sqrt(var > 0 ? var : 0);
    state_ = noiseA_ > kBootNoiseMaxA ? ZeroState::RejectedHigh : ZeroState::Ok;
  }
  ZeroState state() const { return state_; }
  bool ok() const { return state_ == ZeroState::Ok; }
  float offsetMv() const { return offsetMv_; }
  /// Noise floor used for correction: 0 unless the capture is OK.
  float noiseA() const { return ok() ? noiseA_ : 0.0f; }
  float capturedNoiseA() const { return noiseA_; }
  float maxWindowA() const { return maxA_; }
  float meanA() const { return meanA_; }    // mean of the idle window RMS (A)
  float sigmaA() const { return sigmaA_; }  // sample std-dev of the idle window RMS (A)
  int windows() const { return n_; }
  bool biasDrift(float meanMv) const { return ok() && fabsf(meanMv - offsetMv_) > kBiasDriftMv; }

 private:
  ZeroState state_ = ZeroState::Collecting;
  int n_ = 0;
  double sumMv_ = 0, sumI_ = 0, sumI2_ = 0;
  float offsetMv_ = NAN, noiseA_ = NAN, maxA_ = 0, meanA_ = NAN, sigmaA_ = NAN;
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

/// v1.8.0 noise floor F from idle statistics (see header) = OFF threshold. Without a valid capture: cutoffA.
inline float gateFloorA(float meanA, float sigmaA, float maxIdleA, float k, float cutoffA) {
  float t = cutoffA;
  if (meanA >= 0 && sigmaA >= 0) t = fmaxf(t, meanA + k * sigmaA);
  if (maxIdleA >= 0) t = fmaxf(t, maxIdleA);
  return t;
}

/// Hysteresis gate on the RAW window RMS. Closed = BELOW_NOISE_FLOOR.
class NoiseGate {
 public:
  /// floorA = statistical floor F (OFF threshold); ON threshold = F * (1 + hyst).
  void configure(float floorA, float hyst) {
    offA_ = floorA > 0 ? floorA : 0;
    hyst_ = fminf(fmaxf(hyst, kGateHystMin), kGateHystMax);
  }
  /// Returns the value to use: 0 when below the floor, else the quadrature-corrected RMS.
  Corrected apply(float rawA, float noiseA) {
    if (!(rawA >= 0)) { open_ = false; return {0.0f, true}; }
    const float thr = open_ ? offA() : onA();
    open_ = rawA >= thr && rawA > 0;
    if (!open_) return {0.0f, true};
    const float n = noiseA > 0 ? noiseA : 0.0f;
    return {sqrtf(fmaxf(0.0f, rawA * rawA - n * n)), false};
  }
  void reset() { open_ = false; }
  bool open() const { return open_; }
  float onA() const { return fminf(offA_ * (1.0f + hyst_), capA_); }
  void setCap(float capA) { capA_ = capA > 0 ? capA : 1e9f; }
  float offA() const { return offA_; }
  float hyst() const { return hyst_; }

 private:
  float offA_ = 0, hyst_ = kGateHystDefault, capA_ = 1e9f;
  bool open_ = false;
};

// ── v1.8.0 adaptive floor on the 50 Hz-filtered current (metering/HarmonicRms.h) ──
// Boot capture: the first kBootWindows windows (coil OFF >= 30 s after any reset).
// Re-capture: whenever the coil has been OFF with no session for kRecaptureIdleMs, and then
// every kRecapturePeriodMs while that idle period lasts (adapts to a closed enclosure
// without a reboot). A capture interrupted by a session is discarded (previous floor kept).
// Floor F = max(mean + k sigma, max idle, kGateMinA). The gate NEVER exceeds kGateMaxA:
// if F > kGateMaxA the floor is capped and calibrationRequired() is set, so the UI shows
// "Calibration required" instead of silently hiding a real current.
constexpr float kGateMaxA = 1.0f;
constexpr float kGateMinA = 0.05f;
constexpr uint32_t kRecaptureIdleMs = 60000;
constexpr uint32_t kRecapturePeriodMs = 600000;

struct FloorStats {
  bool valid = false;
  float meanA = NAN, sigmaA = NAN, maxA = NAN, noiseA = NAN;  // noiseA = quadratic mean
  uint32_t atMs = 0;
  uint32_t captures = 0;
  bool fromBoot = true;
};

class FloorCapture {
 public:
  void reset() { n_ = 0; s_ = s2_ = 0; max_ = 0; }
  void add(float a) {
    if (!(a >= 0)) return;
    s_ += a;
    s2_ += (double)a * a;
    if (a > max_) max_ = a;
    n_++;
  }
  int n() const { return n_; }
  bool done() const { return n_ >= kBootWindows; }
  FloorStats stats(uint32_t nowMs, bool fromBoot) const {
    FloorStats f;
    if (n_ < 2) return f;
    f.valid = true;
    f.meanA = (float)(s_ / n_);
    const double var = (s2_ - s_ * s_ / n_) / (n_ - 1);
    f.sigmaA = (float)sqrt(var > 0 ? var : 0);
    f.maxA = max_;
    f.noiseA = (float)sqrt(s2_ / n_);
    f.atMs = nowMs;
    f.fromBoot = fromBoot;
    return f;
  }

 private:
  int n_ = 0;
  double s_ = 0, s2_ = 0;
  float max_ = 0;
};

class AdaptiveFloor {
 public:
  /// One valid window: filtered (ungated) current, whether the coil is OFF with no session.
  void window(float filtA, bool idleOff, uint32_t nowMs) {
    if (!boot_) {
      cap_.add(filtA);
      if (cap_.done()) commit(nowMs, true);
      return;
    }
    if (!idleOff) {  // coil ON / session: never learn from it
      idleSince_ = 0;
      capturing_ = false;
      cap_.reset();
      return;
    }
    if (!idleSince_) {
      idleSince_ = nowMs ? nowMs : 1;
      capturedThisIdle_ = false;
    }
    if (!capturing_) {
      const bool first = !capturedThisIdle_ && (uint32_t)(nowMs - idleSince_) >= kRecaptureIdleMs;
      const bool periodic = capturedThisIdle_ && (uint32_t)(nowMs - cur_.atMs) >= kRecapturePeriodMs;
      if (first || periodic) {
        capturing_ = true;
        cap_.reset();
      }
      return;
    }
    cap_.add(filtA);
    if (cap_.done()) {
      commit(nowMs, false);
      capturing_ = false;
      capturedThisIdle_ = true;
    }
  }

  const FloorStats& stats() const { return cur_; }
  bool capturing() const { return !boot_ || capturing_; }

  /// Uncapped statistical floor (A); NAN before the first capture.
  float rawFloorA(float k) const {
    if (!cur_.valid) return NAN;
    return fmaxf(fmaxf(cur_.meanA + k * cur_.sigmaA, cur_.maxA), kGateMinA);
  }
  /// Gate floor used (OFF threshold), never above kGateMaxA. Before the first capture: kGateMaxA.
  float floorA(float k) const {
    const float f = rawFloorA(k);
    return isnan(f) ? kGateMaxA : fminf(f, kGateMaxA);
  }
  /// Measured floor above the 1.0 A cap: the UI must say "Calibration required".
  bool calibrationRequired(float k) const {
    const float f = rawFloorA(k);
    return !isnan(f) && f > kGateMaxA;
  }

 private:
  void commit(uint32_t nowMs, bool fromBoot) {
    const uint32_t n = cur_.captures + 1;
    cur_ = cap_.stats(nowMs, fromBoot);
    cur_.captures = n;
    boot_ = true;
    cap_.reset();
  }
  FloorCapture cap_;
  FloorStats cur_;
  bool boot_ = false, capturing_ = false, capturedThisIdle_ = false;
  uint32_t idleSince_ = 0;
};

/// Capped floor from published stats (same rule as AdaptiveFloor::floorA).
inline float fminf_floor(const FloorStats& f, float k) {
  if (!f.valid) return kGateMaxA;
  return fminf(fmaxf(fmaxf(f.meanA + k * f.sigmaA, f.maxA), kGateMinA), kGateMaxA);
}
inline bool calibrationRequired(const FloorStats& f, float k) {
  return f.valid && fmaxf(fmaxf(f.meanA + k * f.sigmaA, f.maxA), kGateMinA) > kGateMaxA;
}

/// ON threshold for a floor F: F (1 + hyst), capped at kGateMaxA (the gate never exceeds 1.0 A).
inline float gateOnCapped(float floorA, float hyst) { return fminf(floorA * (1.0f + hyst), kGateMaxA); }

}  // namespace ctnf
