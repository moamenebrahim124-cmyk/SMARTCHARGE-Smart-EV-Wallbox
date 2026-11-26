#pragma once
// Welded-contactor detection (2026-11-17, final delivery).
//
// The contactor has no auxiliary contact, so a welded (stuck-closed) main
// contact can only be seen as CURRENT FLOWING WHILE THE CONTACTOR IS COMMANDED
// OPEN. Arduino-free so it is host-tested (firmware/test/test_welded_contactor).
//
// Rules:
//   * judged only while the contactor is commanded OPEN, after a settle time
//     (contacts need time to open; the filtered current needs windows to decay);
//   * only from a VALID current channel (an invalid channel proves nothing);
//   * current above the threshold continuously for `raiseMs` → condition active;
//   * any valid window at/below the threshold resets the timer.
//
// Threshold choice (evidence: firmware/test_results/idle_battery_20261117):
// idle noise with the contactor open produced isolated filtered readings up to
// 3.21 A (raw windows up to 3.68 A), never held for more than ~2.5 s. 4.0 A held
// for 5 s is above every observed idle reading and longer than any burst, so the
// idle noise cannot raise it. It is always at least 2x the current cut-off.
#include <cmath>
#include <cstdint>

class WeldedDetector {
 public:
  WeldedDetector(float thresholdA, uint32_t raiseMs, uint32_t settleMs)
      : thresholdA_(thresholdA), raiseMs_(raiseMs), settleMs_(settleMs) {}

  // Effective threshold: the configured value, but never below 2x the cut-off.
  static float effectiveThreshold(float configuredA, float cutoffA) {
    const float twice = 2.0f * cutoffA;
    return configuredA > twice ? configuredA : twice;
  }

  // Returns true while the welded-contactor condition holds.
  bool update(uint32_t nowMs, bool commandedClosed, bool currentValid, float currentA, float thresholdA) {
    thresholdA_ = thresholdA;
    if (commandedClosed) {  // closed on purpose: current is expected
      openSinceMs_ = 0;
      aboveSinceMs_ = 0;
      return false;
    }
    if (!openSinceMs_) openSinceMs_ = nowMs ? nowMs : 1;
    if (nowMs - openSinceMs_ < settleMs_) {
      aboveSinceMs_ = 0;
      return false;
    }
    if (!currentValid || std::isnan(currentA)) {  // cannot judge — do not accumulate
      aboveSinceMs_ = 0;
      return false;
    }
    if (currentA > thresholdA_) {
      if (!aboveSinceMs_) aboveSinceMs_ = nowMs ? nowMs : 1;
      return nowMs - aboveSinceMs_ >= raiseMs_;
    }
    aboveSinceMs_ = 0;
    return false;
  }

  float threshold() const { return thresholdA_; }

 private:
  float thresholdA_;
  uint32_t raiseMs_;
  uint32_t settleMs_;
  uint32_t openSinceMs_ = 0;
  uint32_t aboveSinceMs_ = 0;
};
