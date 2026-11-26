#pragma once
// Samples the voltage and current sensors synchronously on a dedicated task,
// runs the PowerCalculator per window and publishes the latest Measurement.
//
// Real (ADC) sensors additionally get the filtering validated in
// firmware/sensor_test: 5-point median despike per sample, median of the last
// 3 windows for I and P, and a persistence rule (CT current counts only after
// cfg::kCtPersistWindows consecutive windows above cfg::kCtPersistA).

#include <atomic>

#include "../config.h"
#include "../hal/Interfaces.h"
#include "../types.h"
#include "ChannelValidity.h"
#include "PowerCalculator.h"

class MeasurementEngine {
 public:
  // house: optional second CT (household main), not used for control.
  MeasurementEngine(VoltageSensor& v, CurrentSensor& i, CurrentSensor* house = nullptr)
      : vs_(v), cs_(i), hs_(house) {}
  void begin();
  // Thread-safe copy of the latest processed window.
  Measurement latest();
  uint32_t windows() const { return windows_.load(); }
  uint32_t droppedWindows() const { return dropped_.load(); }  // rejected: sampling interrupted
  uint32_t invalidWindows() const { return invalidWindows_.load(); }  // windows with >= 1 invalid channel (real sensors)

  // Configurable thresholds (persisted by the caller, NVS "sensorcal").
  void setNoAcBelowV(float v) { noAcV_ = v; }
  void setCurrentCutoffA(float a) { iCutoffA_ = a; }
  float noAcBelowV() const { return noAcV_; }
  float currentCutoffA() const { return iCutoffA_; }
  static chv::Limits limits();

 private:
  // Median-of-3-windows + persistence filter for one CT channel (real sensors).
  struct CtFilter {
    float i[3] = {0, 0, 0}, p[3] = {0, 0, 0};
    int n = 0, above = 0;
    void reset() { n = above = 0; }
    void apply(float& irms, float& watts, float cutoffA);
  };

  static void taskEntry(void* self);
  void run();

  VoltageSensor& vs_;
  CurrentSensor& cs_;
  CurrentSensor* hs_;
  CtFilter carFilter_, houseFilter_;
  portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
  Measurement latest_;
  std::atomic<uint32_t> windows_{0};
  std::atomic<uint32_t> dropped_{0};
  std::atomic<uint32_t> invalidWindows_{0};
  chv::Debounce vDeb_, iDeb_;
  volatile float noAcV_ = cfg::kNoAcDefaultV;
  volatile float iCutoffA_ = cfg::kCtPersistA;
};
