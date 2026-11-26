#pragma once
// House load management — pure C++ (no Arduino), host-testable.
//
// Input: one sample per measurement window: total house current (includes the
// EV, the wallbox is fed from the house panel) and whether it is usable.
//
//   OK          charging allowed
//   PAUSED      house load too high: charging not allowed (a running session is
//               paused, relay OFF, and resumed automatically later)
//   UNAVAILABLE no usable house reading (CT missing / invalid): charging not
//               allowed, reason shown
//
// Rules (user spec 2026-10-20):
//   OK → PAUSED       house > limit for kPauseWindows consecutive VALID windows
//                     (invalid windows neither count nor reset)
//   PAUSED → OK       house < limit − evNominal − margin, sustained resumeHoldMs
//                     (any reading at/above the threshold or any invalid window
//                     restarts the hold)
//   → UNAVAILABLE     at boot (no reading yet) and after unavailableWindows
//                     consecutive invalid windows. Leaving it needs the same
//                     sustained-low condition as PAUSED → OK (conservative).
//   Relay switching   OFF is never delayed. An automatic ON (resume) also needs
//                     minSwitchMs since the last relay switch.

#include <stdint.h>

enum class LmState : uint8_t { Ok, Paused, Unavailable };

inline const char* wire(LmState s) {
  switch (s) {
    case LmState::Ok: return "OK";
    case LmState::Paused: return "PAUSED";
    case LmState::Unavailable: return "UNAVAILABLE";
  }
  return "UNAVAILABLE";
}

struct LmConfig {
  float limitA = 40.0f;          // house main limit (NVS, user-set)
  float evNominalA = 16.0f;      // EV draw assumed when deciding to resume
  float marginA = 4.0f;
  int pauseWindows = 5;
  uint32_t resumeHoldMs = 60000;
  uint32_t minSwitchMs = 120000;
  int unavailableWindows = 8;
};

class LoadManager {
 public:
  explicit LoadManager(const LmConfig& c = LmConfig()) : c_(c) {}

  void setLimit(float a) { c_.limitA = a; }
  const LmConfig& config() const { return c_; }
  float resumeBelowA() const { return c_.limitA - c_.evNominalA - c_.marginA; }

  // One measurement window. valid=false: no usable house reading.
  void update(bool valid, float houseA, uint32_t now) {
    if (!valid) {
      // over_ untouched: invalid windows neither count towards nor reset a pause.
      holdSinceMs_ = kNoHold;
      if (invalidRun_ < c_.unavailableWindows) invalidRun_++;
      if (invalidRun_ >= c_.unavailableWindows && state_ != LmState::Unavailable) enter(LmState::Unavailable, now);
      return;
    }
    invalidRun_ = 0;
    houseA_ = houseA;
    haveReading_ = true;

    if (state_ == LmState::Ok) {
      over_ = houseA > c_.limitA ? over_ + 1 : 0;
      if (over_ >= c_.pauseWindows) enter(LmState::Paused, now);
      return;
    }
    // PAUSED or UNAVAILABLE: wait for a sustained low reading.
    if (houseA < resumeBelowA()) {
      if (holdSinceMs_ == kNoHold) holdSinceMs_ = now;
      if (now - holdSinceMs_ >= c_.resumeHoldMs) enter(LmState::Ok, now);
    } else {
      holdSinceMs_ = kNoHold;
    }
  }

  LmState state() const { return state_; }
  bool chargingAllowed() const { return state_ == LmState::Ok; }
  float houseA() const { return haveReading_ ? houseA_ : -1.0f; }  // -1 = never read
  uint32_t stateSinceMs() const { return sinceMs_; }

  // Relay switch bookkeeping (any ON/OFF of the charging relay).
  void noteSwitch(uint32_t now) { lastSwitchMs_ = now; switched_ = true; }
  // Automatic resume allowed now? (state OK and min interval since last switch)
  bool autoResumeAllowed(uint32_t now) const {
    return state_ == LmState::Ok && (!switched_ || now - lastSwitchMs_ >= c_.minSwitchMs);
  }
  uint32_t msUntilSwitchAllowed(uint32_t now) const {
    if (!switched_ || now - lastSwitchMs_ >= c_.minSwitchMs) return 0;
    return c_.minSwitchMs - (now - lastSwitchMs_);
  }

 private:
  static constexpr uint32_t kNoHold = 0xFFFFFFFFu;
  void enter(LmState s, uint32_t now) {
    state_ = s;
    sinceMs_ = now;
    over_ = 0;
    holdSinceMs_ = kNoHold;
  }

  LmConfig c_;
  LmState state_ = LmState::Unavailable;  // no reading yet at boot
  uint32_t sinceMs_ = 0;
  int over_ = 0;
  int invalidRun_ = 0;
  uint32_t holdSinceMs_ = kNoHold;
  float houseA_ = 0;
  bool haveReading_ = false;
  uint32_t lastSwitchMs_ = 0;
  bool switched_ = false;
};
