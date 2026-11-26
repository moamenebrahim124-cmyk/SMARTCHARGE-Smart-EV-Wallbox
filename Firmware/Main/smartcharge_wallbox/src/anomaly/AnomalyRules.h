#pragma once
// Deterministic baseline (Python mirror: edge_ai/training/rules.py). Streaming,
// integer counters only. Thresholds: RuleConfig defaults (= exported model's
// rule_config; the values tuned on validation data overfit and are NOT used).

#include <math.h>

#include "AnomalyTypes.h"

namespace anomaly {

struct RuleConfig {
  float offCurrentA = 1.0f;  int offS = 3;        // current while contactor commanded OFF
  float vMin = 150.0f, vMax = 280.0f;             // implausible voltage
  float zeroVV = 50.0f, zeroVLoadA = 1.0f;        // current with ~zero voltage
  int missingS = 2;  int staleS = 3;              // dropout / frozen values
  float houseLimitA = 40.0f;  int overLimitS = 5; // house main (house + EV) over the limit
  bool houseRules = true;                         // false = EV-only (REAL: no house CT): no OVER_LIMIT,
                                                  // house value ignored by the stale check
  float absOcA = 22.0f;  int absOcS = 2;          // VA-Protector OC level
  float creepA = 21.0f;  int creepS = 5;          // pattern baseline: overcurrent creep
  float fluctStdA = 1.0f;                         // pattern baseline: std_i10
  float sagSlope = -0.5f, sagVstd = 2.0f;         // pattern baseline: V/A slope, V std (Run 4: 2.0 V, tuned on
                                                  // validation; 1.2 V fired on normal Egyptian feeder variation)
  float loadA = 2.0f;  int warmupS = 12;          // pattern rules after 12 s under load
};

class Rules {
 public:
  explicit Rules(const RuleConfig& c = RuleConfig()) : c_(c) {}
  void reset() { st_ = State{}; }
  const RuleConfig& config() const { return c_; }
  void setHouseLimit(float a) { c_.houseLimitA = a; }
  void setHouseRules(bool on) { c_.houseRules = on; }

  uint16_t step(const Frame& f, const Features& x) {
    uint16_t flags = 0;
    if (!f.valid) {
      st_.missing++;
      st_.repeat = 0;
      st_.age = 0;
      st_.hasLast = false;
      if (st_.missing >= c_.missingS) flags |= kDropoutStaleFlag;
      return flags;
    }
    st_.missing = 0;
    const bool finite = isfinite(f.v) && isfinite(f.iEv);
    if (!finite || f.saturated || f.v < c_.vMin || f.v > c_.vMax || (f.iEv > c_.zeroVLoadA && f.v < c_.zeroVV))
      flags |= kImplausibleFlag;
    // House value: compared only when house rules are on; two NaN readings
    // (no house CT) count as equal so a frozen EV/V stream is still detected.
    const bool houseSame = !c_.houseRules || f.iHouse == st_.lh || (isnan(f.iHouse) && isnan(st_.lh));
    const bool same = finite && st_.hasLast && f.v == st_.lv && f.iEv == st_.li && houseSame;
    st_.repeat = same ? st_.repeat + 1 : 0;
    st_.lv = f.v; st_.li = f.iEv; st_.lh = f.iHouse; st_.hasLast = finite;
    if (st_.repeat >= c_.staleS - 1) flags |= kDropoutStaleFlag;
    if (!finite) {
      st_.off = st_.over = st_.oc = st_.creep = st_.age = 0;
      return flags;
    }
    st_.off = (!f.contactor && f.iEv > c_.offCurrentA) ? st_.off + 1 : 0;
    if (st_.off >= c_.offS) flags |= kCurrentWhileOffFlag;
    st_.over = (c_.houseRules && isfinite(f.iHouse) && f.iHouse > c_.houseLimitA) ? st_.over + 1 : 0;
    if (st_.over >= c_.overLimitS) flags |= kOverLimitFlag;
    st_.oc = f.iEv > c_.absOcA ? st_.oc + 1 : 0;
    if (st_.oc >= c_.absOcS) flags |= kAbsOvercurrentFlag;
    st_.age = (f.contactor && f.iEv > c_.loadA && x.ready10) ? st_.age + 1 : 0;
    const bool loaded = st_.age >= c_.warmupS;
    st_.creep = (f.contactor && f.iEv > c_.creepA) ? st_.creep + 1 : 0;
    if (st_.creep >= c_.creepS) flags |= kCreepRuleFlag;
    if (loaded && x.stdI10 > c_.fluctStdA) flags |= kFluctRuleFlag;
    if (loaded && (x.slopeVi10 <= c_.sagSlope || x.vstd10 >= c_.sagVstd)) flags |= kSagRuleFlag;
    return flags;
  }

  // Class named by the rules (priority order), kNormal when none fired.
  static uint8_t classOf(uint16_t flags) {
    if (flags & kImplausibleFlag) return kImplausibleValues;
    if (flags & kDropoutStaleFlag) return kDropoutStale;
    if (flags & kCurrentWhileOffFlag) return kCurrentWhileOff;
    if (flags & kOverLimitFlag) return kOverLimit;
    if (flags & (kAbsOvercurrentFlag | kCreepRuleFlag)) return kOvercurrentCreep;
    if (flags & kFluctRuleFlag) return kCurrentFluctuation;
    if (flags & kSagRuleFlag) return kVoltageSagUnderLoad;
    return kNormal;
  }

 private:
  struct State {
    int off = 0, missing = 0, repeat = 0, over = 0, oc = 0, creep = 0, age = 0;
    float lv = 0, li = 0, lh = 0;
    bool hasLast = false;
  };
  RuleConfig c_;
  State st_;
};

}  // namespace anomaly
