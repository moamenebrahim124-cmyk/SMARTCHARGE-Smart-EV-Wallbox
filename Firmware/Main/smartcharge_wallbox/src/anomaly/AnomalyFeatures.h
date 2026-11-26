#pragma once
// Feature extraction — THE single definition (Python mirror: edge_ai/training/features.py,
// parity checked by edge_ai/tests/test_parity.py). Fixed-size ring, no allocation.

#include "AnomalyTypes.h"

namespace anomaly {

class FeatureExtractor {
 public:
  static constexpr int kW10 = 10, kMin10 = 5, kW60 = 60, kMin60 = 30;
  static constexpr float kLoadA = 2.0f;        // "under load" current
  static constexpr float kSlopeMinVar = 1.0f;  // A^2: V-vs-I slope only with enough current variation

  void reset();
  // Adds one frame and returns the features of the window ending with it.
  const Features& push(const Frame& f);
  const Features& last() const { return out_; }

 private:
  struct Slot {
    float v, i;
    uint8_t ok;
  };
  Slot ring_[kW60] = {};
  int head_ = 0;     // next write position
  int count_ = 0;    // frames held (<= kW60)
  Features out_{};
};

}  // namespace anomaly
