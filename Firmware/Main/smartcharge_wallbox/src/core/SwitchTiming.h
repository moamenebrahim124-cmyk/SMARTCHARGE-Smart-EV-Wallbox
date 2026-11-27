#pragma once
// Contactor anti-chatter timing — pure C++ (no Arduino), host-tested in
// test/test_coil_interlock.
//
// Minimum OFF time: the coil may be energized only kMinOffMs after it was last
// de-energized (and after boot). Applies to EVERY ON: user START / RESUME and
// the automatic resume paths. A START inside that time is REJECTED by the
// controller with MIN_SWITCH_INTERVAL (never accepted and then failed).
//
// Minimum ON time: an AUTOMATIC, non-protective OFF (load-management pause) is
// deferred until the coil has been ON for kMinOnMs. Protective / user OFFs are
// NEVER delayed: STOP (card, app, cloud), faults, grid loss, undervoltage,
// stale data, interlock — they switch OFF immediately.

#include <stdint.h>

class SwitchTiming {
 public:
  SwitchTiming(uint32_t minOnMs, uint32_t minOffMs) : minOnMs_(minOnMs), minOffMs_(minOffMs) {}

  void boot(uint32_t nowMs) {
    on_ = false;
    lastChangeMs_ = nowMs;  // boot counts as an OFF edge: no ON within minOffMs of a reset
  }

  /// Record the commanded coil state (call on every change).
  void note(bool on, uint32_t nowMs) {
    if (on == on_) return;
    on_ = on;
    lastChangeMs_ = nowMs;
  }

  bool on() const { return on_; }

  /// Milliseconds until an ON is allowed (0 = now).
  uint32_t onBlockedForMs(uint32_t nowMs) const {
    if (on_) return 0;
    const uint32_t e = nowMs - lastChangeMs_;
    return e >= minOffMs_ ? 0 : minOffMs_ - e;
  }

  /// Milliseconds until an automatic (non-protective) OFF is allowed (0 = now).
  uint32_t autoOffBlockedForMs(uint32_t nowMs) const {
    if (!on_) return 0;
    const uint32_t e = nowMs - lastChangeMs_;
    return e >= minOnMs_ ? 0 : minOnMs_ - e;
  }

  uint32_t minOnMs() const { return minOnMs_; }
  uint32_t minOffMs() const { return minOffMs_; }

 private:
  uint32_t minOnMs_, minOffMs_;
  bool on_ = false;
  uint32_t lastChangeMs_ = 0;
};
