#pragma once
// Edge-AI anomaly detection (Run 3) — shared types. Portable C++ (no Arduino):
// compiled into the firmware and natively for host tests (firmware/test/test_anomaly).
//
// ADVISORY ONLY: nothing in src/anomaly/ touches a GPIO, the relay or the
// contactor. The only optional action (auto-pause, OFF by default) is a request
// that the sketch hands to WallboxController::pauseCharging(), the existing
// safety state machine, which validates it like any other PAUSE.

#include <stdint.h>

namespace anomaly {

// One 1 s frame: aggregate of the metering windows of that second.
struct Frame {
  uint8_t valid = 0;      // 1 = a fresh, plausible measurement arrived this second
  uint8_t contactor = 0;  // 1 = contactor commanded ON
  uint8_t saturated = 0;  // 1 = ADC clipping reported by a channel
  float v = 0;            // Vrms [V]
  float iEv = 0;          // Irms EV CT [A]
  float iHouse = 0;       // Irms house-main CT [A] (house + EV)
  float p = 0;            // active power EV channel [W]
  float s = 0;            // apparent power EV channel [VA]
};

// Feature definition: see AnomalyFeatures.cpp (mirrored in edge_ai/training/features.py).
struct Features {
  float v = 0, iEv = 0, iHouse = 0, p = 0, s = 0, pf = 0;
  uint8_t contactor = 0;
  float stdI10 = 0, rangeI10 = 0, rstdI10 = 0, vstd10 = 0, slopeVi10 = 0, itrend60 = 0;
  uint8_t ready10 = 0, ready60 = 0, underLoad = 0;
};

enum Class : uint8_t {
  kNormal = 0,
  kCurrentFluctuation,
  kVoltageSagUnderLoad,
  kOvercurrentCreep,
  kCurrentWhileOff,
  kImplausibleValues,
  kDropoutStale,
  kOverLimit,
};

inline const char* className(uint8_t c) {
  switch (c) {
    case kNormal: return "normal";
    case kCurrentFluctuation: return "current_fluctuation";
    case kVoltageSagUnderLoad: return "voltage_sag_under_load";
    case kOvercurrentCreep: return "overcurrent_creep";
    case kCurrentWhileOff: return "current_while_off";
    case kImplausibleValues: return "implausible_values";
    case kDropoutStale: return "dropout_stale";
    case kOverLimit: return "over_limit";
  }
  return "normal";
}

// Rule flag bits (edge_ai/training/rules.py uses the same values).
enum RuleFlag : uint16_t {
  kCurrentWhileOffFlag = 1 << 0,
  kImplausibleFlag = 1 << 1,
  kDropoutStaleFlag = 1 << 2,
  kOverLimitFlag = 1 << 3,
  kAbsOvercurrentFlag = 1 << 4,
  kCreepRuleFlag = 1 << 5,
  kFluctRuleFlag = 1 << 6,
  kSagRuleFlag = 1 << 7,
};
constexpr uint16_t kSafetyFlags = kCurrentWhileOffFlag | kImplausibleFlag | kDropoutStaleFlag | kOverLimitFlag | kAbsOvercurrentFlag;
constexpr uint16_t kPatternFlags = kCreepRuleFlag | kFluctRuleFlag | kSagRuleFlag;
constexpr uint16_t kAllRuleFlags[] = {kCurrentWhileOffFlag, kImplausibleFlag, kDropoutStaleFlag, kOverLimitFlag,
                                      kAbsOvercurrentFlag, kCreepRuleFlag, kFluctRuleFlag, kSagRuleFlag};

inline const char* flagName(uint16_t f) {
  switch (f) {
    case kCurrentWhileOffFlag: return "CURRENT_WHILE_OFF";
    case kImplausibleFlag: return "IMPLAUSIBLE";
    case kDropoutStaleFlag: return "DROPOUT_STALE";
    case kOverLimitFlag: return "OVER_LIMIT";
    case kAbsOvercurrentFlag: return "ABS_OVERCURRENT";
    case kCreepRuleFlag: return "CREEP_RULE";
    case kFluctRuleFlag: return "FLUCT_RULE";
    case kSagRuleFlag: return "SAG_RULE";
  }
  return "UNKNOWN";
}

enum class Source : uint8_t { Sim, Real };
inline const char* sourceName(Source s) { return s == Source::Sim ? "SIM" : "REAL"; }

}  // namespace anomaly
