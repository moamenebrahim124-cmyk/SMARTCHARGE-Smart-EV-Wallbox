#pragma once
// Single-phase AC signal processing over one sampling window.
// Works on calibrated instantaneous samples — independent of whether they came
// from the simulator or from the ESP32 ADC (ZMPT101B / SCT-013).

#include "../types.h"

class PowerCalculator {
 public:
  struct Result {
    float vrms = 0, irms = 0, activeW = 0, apparentVA = 0, pf = NAN, freqHz = NAN;
    int zeroCrossings = 0;
  };

  // v, i: samples; tUs: sample timestamps (µs, relative). n samples.
  static Result compute(const float* v, const float* i, const uint32_t* tUs, int n);
};

// Integrates active power over real elapsed time.
class EnergyMeter {
 public:
  void reset(double wh = 0) { wh_ = wh; }
  void add(float watts, uint32_t dtMs) {
    if (watts > 0) wh_ += (double)watts * dtMs / 3600000.0;
  }
  double wh() const { return wh_; }

 private:
  double wh_ = 0;
};
