#pragma once
// Undervoltage policy (Run 6, user-confirmed 2026-10-27) — pure C++ (no
// Arduino), host-testable. Replaces the former 207 V lower limit.
//
//   OK            charging allowed
//   UNDERVOLTAGE  supply below stopBelowV for stopAfterMs CONTINUOUSLY:
//                 charging not allowed (a running session is PAUSED, relay
//                 OFF; START/resume refused)
//
// Rules:
//   OK → UNDERVOLTAGE   every valid window < stopBelowV for stopAfterMs
//                       (default 195 V for 10 s). A valid window at/above
//                       stopBelowV restarts the timer: short dips never stop.
//                       Invalid windows neither count nor reset (they have no
//                       usable value; sensor faults have their own handling).
//   UNDERVOLTAGE → OK   every valid window >= resumeAtV for resumeAfterMs
//                       (default 200 V for 30 s, hysteresis). Any window below
//                       resumeAtV, or an invalid window, restarts the hold.
//   Leaving UNDERVOLTAGE does NOT switch anything by itself: the controller
//   resumes a paused session only through its normal automatic-resume path
//   (core/AutoResume.h: preconditions + minimum relay switch interval).
//
// The stop threshold must stay ABOVE the VA-Protector undervoltage trip
// (190 V): any configuration with stopBelowV <= 190 V is rejected, so the
// software pause always comes before the hardware protector cuts the supply.
// Overvoltage (253 V) and overcurrent are handled elsewhere (unchanged).

#include <stdint.h>

struct UvConfig {
  float stopBelowV = 195.0f;
  uint32_t stopAfterMs = 10000;
  float resumeAtV = 200.0f;
  uint32_t resumeAfterMs = 30000;
};

enum class UvState : uint8_t { Ok, Undervoltage };

inline const char* wire(UvState s) { return s == UvState::Ok ? "OK" : "UNDERVOLTAGE"; }

class UndervoltagePolicy {
 public:
  static constexpr float kProtectorTripV = 190.0f;  // VA-Protector UV trip (hardware)
  static constexpr float kMaxThresholdV = 230.0f;    // sanity: thresholds below nominal
  static constexpr uint32_t kMinStopMs = 1000, kMaxStopMs = 120000;
  static constexpr uint32_t kMinResumeMs = 5000, kMaxResumeMs = 1800000;

  /// nullptr when valid, else the reason (shown to the user / logged).
  static const char* validate(const UvConfig& c) {
    if (!(c.stopBelowV > kProtectorTripV)) return "stop threshold must be above the 190 V VA-Protector trip";
    if (!(c.stopBelowV <= kMaxThresholdV)) return "stop threshold too high";
    if (!(c.resumeAtV > c.stopBelowV)) return "resume threshold must be above the stop threshold (hysteresis)";
    if (!(c.resumeAtV <= kMaxThresholdV)) return "resume threshold too high";
    if (c.stopAfterMs < kMinStopMs || c.stopAfterMs > kMaxStopMs) return "stop delay must be 1-120 s";
    if (c.resumeAfterMs < kMinResumeMs || c.resumeAfterMs > kMaxResumeMs) return "resume delay must be 5-1800 s";
    return nullptr;
  }

  explicit UndervoltagePolicy(const UvConfig& c = UvConfig()) : c_(c) {}

  /// Applies a new configuration if valid (returns false and keeps the old one otherwise).
  bool configure(const UvConfig& c) {
    if (validate(c)) return false;
    c_ = c;
    lowSinceMs_ = highSinceMs_ = kNone;
    return true;
  }
  const UvConfig& config() const { return c_; }

  /// One measurement window. valid=false: no usable voltage value.
  void update(bool valid, float v, uint32_t now) {
    if (state_ == UvState::Ok) {
      if (!valid) return;  // neither counts nor resets
      if (v < c_.stopBelowV) {
        if (lowSinceMs_ == kNone) lowSinceMs_ = now;
        if (now - lowSinceMs_ >= c_.stopAfterMs) enter(UvState::Undervoltage, now);
      } else {
        lowSinceMs_ = kNone;
      }
      return;
    }
    if (valid && v >= c_.resumeAtV) {
      if (highSinceMs_ == kNone) highSinceMs_ = now;
      if (now - highSinceMs_ >= c_.resumeAfterMs) enter(UvState::Ok, now);
    } else {
      highSinceMs_ = kNone;
    }
  }

  UvState state() const { return state_; }
  bool chargingAllowed() const { return state_ == UvState::Ok; }
  uint32_t stateSinceMs() const { return sinceMs_; }
  /// Below the stop threshold right now and counting (OK state only).
  bool lowPending() const { return state_ == UvState::Ok && lowSinceMs_ != kNone; }
  /// Above the resume threshold and counting (UNDERVOLTAGE state only).
  bool recovering() const { return state_ == UvState::Undervoltage && highSinceMs_ != kNone; }
  /// Wire label: OK | LOW_PENDING | UNDERVOLTAGE | RECOVERING.
  const char* phase() const {
    if (state_ == UvState::Ok) return lowPending() ? "LOW_PENDING" : "OK";
    return recovering() ? "RECOVERING" : "UNDERVOLTAGE";
  }
  uint32_t events() const { return events_; }

 private:
  static constexpr uint32_t kNone = 0xFFFFFFFFu;
  void enter(UvState s, uint32_t now) {
    state_ = s;
    sinceMs_ = now;
    lowSinceMs_ = highSinceMs_ = kNone;
    if (s == UvState::Undervoltage) events_++;
  }

  UvConfig c_;
  UvState state_ = UvState::Ok;
  uint32_t sinceMs_ = 0;
  uint32_t lowSinceMs_ = kNone;
  uint32_t highSinceMs_ = kNone;
  uint32_t events_ = 0;
};
