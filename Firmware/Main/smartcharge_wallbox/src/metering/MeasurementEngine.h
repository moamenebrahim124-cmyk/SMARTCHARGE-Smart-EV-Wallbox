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
#include "CtNoiseFloor.h"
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

  // CT noise floor (CT_NOISE_FILTER=1): boot auto-zero result for telemetry.
  static constexpr bool noiseFilterEnabled() { return CT_NOISE_FILTER != 0; }
  ctnf::ZeroState zeroState() const { return zero_.state(); }
  float zeroOffsetMv() const { return zero_.offsetMv(); }
  float noiseFloorA() const { return zero_.capturedNoiseA(); }
  // v1.8.0 statistical gate: floor F = max(cut-off, mu + k sigma, max idle) from the boot capture
  // = OFF threshold; ON threshold = F (1 + hyst).
  float deadbandA() const { return gateFloorA(); }
  float gateFloorA() const {
    return zero_.ok() ? ctnf::gateFloorA(zero_.meanA(), zero_.sigmaA(), zero_.maxWindowA(), gateK_, iCutoffA_) : iCutoffA_;
  }
  float gateOnA() const { return gateFloorA() * (1.0f + gateHyst_); }
  float gateOffA() const { return gateFloorA(); }
  float idleMeanA() const { return zero_.meanA(); }
  float idleSigmaA() const { return zero_.sigmaA(); }
  float idleMaxA() const { return zero_.maxWindowA(); }
  int idleWindows() const { return zero_.windows(); }
  void setGate(float k, float hyst) { gateK_ = k; gateHyst_ = hyst; }
  float gateK() const { return gateK_; }
  float gateHyst() const { return gateHyst_; }

  // Raw-window diagnostics (`meter raw i|v`, GET /api/v1/diag/raw). Read-only.
  // The exact samples that entered the pipeline for one published window
  // (before despike, as returned by the sensor: amps / volts), their real
  // timestamps, and what the pipeline made of THAT window: PowerCalculator
  // Irms and the reported current after the noise filter.
  struct RawSnapshot {
    float i[cfg::kWindowSamples];
    float v[cfg::kWindowSamples];
    uint32_t tUs[cfg::kWindowSamples];
    uint32_t n = 0, window = 0;
    float irmsCalcA = NAN;   // PowerCalculator::compute on the despiked window
    float currentA = NAN;    // reported Measurement.currentA (after filter / cut-off)
    float vrmsCalc = NAN;
  };
  // Copies the latest snapshot; false if none yet or busy for > waitMs.
  bool copyRawSnapshot(RawSnapshot& out, uint32_t waitMs = 500);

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
  ctnf::BootZero zero_;          // CT_NOISE_FILTER only
  ctnf::NoiseGate gate_;         // CT_NOISE_FILTER only (v1.8.0)
  volatile float gateK_ = ctnf::kGateSigmaDefault;
  volatile float gateHyst_ = ctnf::kGateHystDefault;
  float lastFreqHz_ = 50.0f;     // whole-cycle window length (CT_NOISE_FILTER)
  volatile float noAcV_ = cfg::kNoAcDefaultV;
  volatile float iCutoffA_ = cfg::kCtPersistA;
  SemaphoreHandle_t snapLock_ = nullptr;
};
