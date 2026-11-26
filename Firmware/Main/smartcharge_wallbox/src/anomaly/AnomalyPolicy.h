#pragma once
// Action policy (advisory). Warn after N consecutive anomalous frames.
// Optional auto-pause after M frames — OFF by default — only for the REAL data
// source and only as a *request*: the sketch passes it to
// WallboxController::pauseCharging() (the existing safety state machine, which
// accepts it only from CHARGING). Nothing here can close or open the relay, and
// nothing here can bypass or relax the existing protection logic.

#include <stdint.h>

#include "AnomalyTypes.h"

#ifndef ANOMALY_AUTO_PAUSE
#define ANOMALY_AUTO_PAUSE 0  // build flag; default OFF
#endif

namespace anomaly {

struct PolicyConfig {
  uint16_t warnAfterN = 5;          // = model::kNConsec (training used the same N)
  bool autoPause = ANOMALY_AUTO_PAUSE;
  uint16_t pauseAfterM = 30;        // >= warnAfterN
};

struct PolicyOutput {
  bool warn = false;          // warning active (TFT + app)
  bool newWarning = false;    // first frame of this warning
  bool pauseRequest = false;  // ask the state machine to PAUSE (REAL source, autoPause on, once per run)
  bool pauseSuppressedSim = false;  // would have requested, but the source is SIM
  uint16_t consecutive = 0;
};

class Policy {
 public:
  explicit Policy(const PolicyConfig& c = PolicyConfig()) : c_(c) {}
  const PolicyConfig& config() const { return c_; }
  void reset() { run_ = 0; pausedThisRun_ = false; }

  PolicyOutput step(bool anomalous, Source src) {
    PolicyOutput o;
    if (!anomalous) {
      run_ = 0;
      pausedThisRun_ = false;
      return o;
    }
    if (run_ < 65535) run_++;
    o.consecutive = run_;
    o.warn = run_ >= c_.warnAfterN;
    o.newWarning = run_ == c_.warnAfterN;
    if (c_.autoPause && run_ >= c_.pauseAfterM && !pausedThisRun_) {
      pausedThisRun_ = true;
      if (src == Source::Real) o.pauseRequest = true;
      else o.pauseSuppressedSim = true;  // SIM data never acts on the real state machine
    }
    return o;
  }

 private:
  PolicyConfig c_;
  uint16_t run_ = 0;
  bool pausedThisRun_ = false;
};

}  // namespace anomaly
