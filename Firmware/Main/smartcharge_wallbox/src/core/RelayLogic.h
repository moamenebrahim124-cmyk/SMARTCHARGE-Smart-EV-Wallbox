#pragma once
// Relay switching policy — pure C++ (no Arduino), unit-tested on the host
// (test/test_relay_logic). RelayController (hal/) applies the result to GPIO12.
//
// Rules:
// - OFF after boot; the first ON is allowed only after the minimum OFF time
//   (a reset loop can never make the relay chatter).
// - requestOn() is refused while a fault is active or while the minimum OFF
//   time since the last OFF has not elapsed.
// - A fault switches the relay OFF immediately (forceOff).
// - OFF requests are always honoured immediately.

#include <stdint.h>

enum class RelayRefusal : uint8_t { None, FaultActive, MinOffTime };

inline const char* wire(RelayRefusal r) {
  switch (r) {
    case RelayRefusal::None: return "NONE";
    case RelayRefusal::FaultActive: return "FAULT_ACTIVE";
    case RelayRefusal::MinOffTime: return "MIN_OFF_TIME";
  }
  return "NONE";
}

class RelayLogic {
 public:
  explicit RelayLogic(uint32_t minOffMs = 2000) : minOffMs_(minOffMs) {}

  void boot(uint32_t nowMs) {
    on_ = false;
    fault_ = false;
    lastOffMs_ = nowMs;
    reason_ = "boot";
  }

  RelayRefusal requestOn(uint32_t nowMs) {
    if (fault_) return RelayRefusal::FaultActive;
    if (on_) return RelayRefusal::None;
    if ((uint32_t)(nowMs - lastOffMs_) < minOffMs_) return RelayRefusal::MinOffTime;
    on_ = true;
    reason_ = "request";
    return RelayRefusal::None;
  }

  // Returns true if the relay was ON (i.e. the output changed).
  bool requestOff(uint32_t nowMs, const char* reason = "request") { return off(nowMs, reason); }
  bool forceOff(uint32_t nowMs, const char* reason) { return off(nowMs, reason); }

  // Fault input: while active, ON is refused; becoming active forces OFF.
  bool setFault(bool active, uint32_t nowMs) {
    fault_ = active;
    return active ? off(nowMs, "fault") : false;
  }

  bool isOn() const { return on_; }
  bool faultActive() const { return fault_; }
  const char* lastReason() const { return reason_; }
  uint32_t minOffMs() const { return minOffMs_; }

 private:
  bool off(uint32_t nowMs, const char* reason) {
    reason_ = reason;
    if (!on_) return false;
    on_ = false;
    lastOffMs_ = nowMs;
    return true;
  }

  uint32_t minOffMs_;
  bool on_ = false;
  bool fault_ = false;
  uint32_t lastOffMs_ = 0;
  const char* reason_ = "boot";
};
