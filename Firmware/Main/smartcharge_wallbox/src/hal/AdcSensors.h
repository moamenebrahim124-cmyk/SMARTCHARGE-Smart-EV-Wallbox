#pragma once
// Real sensors on ESP32 ADC1 (METER_BACKEND == METER_ADC). Same algorithm as
// the bench sketch firmware/sensor_test (validated there):
//   - 11 dB attenuation, analogReadMilliVolts() (eFuse ADC calibration)
//   - per window: 5-point median despike, min / max / mean (dynamic midpoint,
//     never hard-coded), fault classification
//   - instantaneous value = pin volts × factor; the PowerCalculator removes the
//     DC midpoint per window
//
// Calibration factors (V or A per 1 V rms at the pin) live in NVS namespace
// "sensorcal" (shared with sensor_test): keys v / i1 / i2, provenance
// v_src / i1_src / i2_src = "reference" | "nominal". A CT without a stored
// factor uses its nominal rating ("nominal, uncalibrated"); the voltage channel
// without a factor is NOT_CALIBRATED and reported unavailable.
//
// Wiring (user-verified): see cfg::kCarCtPin / kVoltagePin / kHouseCtPin.

#include <Arduino.h>
#include <Preferences.h>

#include "../config.h"
#include "Interfaces.h"
#include "../metering/ChannelValidity.h"

class AdcChannel {
 public:
  enum class Status : uint8_t { Starting, Ok, NotCalibrated, Flat, MidpointOut, Clipping };

  struct Stats {
    float minMv = NAN, maxMv = NAN, meanMv = NAN;
    float acRmsMv = NAN;  // AC RMS at the pin after mean removal (noise floor / signal level)
  };

  AdcChannel(int pin, const char* key, const char* srcKey, float nominal)
      : pin_(pin), key_(key), srcKey_(srcKey), nominal_(nominal) {}

  void begin() {
    analogReadResolution(12);
    analogSetPinAttenuation(pin_, ADC_11db);
    analogReadMilliVolts(pin_);  // warm-up
    Preferences p;
    p.begin("sensorcal", false);
    if (p.isKey(key_)) {
      factor_ = p.getFloat(key_);
      calibrated_ = p.getString(srcKey_, "nominal") == "reference";
      char gk[16];
      snprintf(gk, sizeof(gk), "%s_g", key_);
      verified_ = calibrated_ && p.getUChar(gk, 0) == 1;
    } else {
      factor_ = nominal_;
      calibrated_ = false;
      if (nominal_ > 0 && !p.isKey(srcKey_)) p.putString(srcKey_, "nominal");
    }
    p.end();
  }

  float read() {
    const uint16_t mv = analogReadMilliVolts(pin_);
    if (n_ < cfg::kWindowSamples) buf_[n_++] = mv;
    return mv / 1000.0f * factor_ * testScale_;
  }

  // Bench test injection (RELAY_HW_DISABLED builds only, never persisted,
  // cleared on reboot): scale the reading, or force a sensor status.
  void setTestScale(float s) { testScale_ = s > 0 ? s : 1.0f; }
  void setTestForce(Status s, bool on) { testForce_ = s; testForceOn_ = on; }
  bool testActive() const { return testScale_ != 1.0f || testForceOn_; }

  void beginWindow() { n_ = 0; }
  /// Diagnostics (`meter raw`): copy of the last window's pin samples (mV). Not
  /// synchronised with the sampling task: may mix two windows; for inspection only.
  uint32_t copySamples(uint16_t* dst, uint32_t max) const {
    const uint32_t n = n_ < max ? n_ : max;
    for (uint32_t k = 0; k < n; k++) dst[k] = buf_[k];
    return n;
  }

  void endWindow() {
    if (n_ < 8) return;
    float mn = 1e9f, mx = -1e9f;
    double sum = 0, sum2 = 0;
    for (uint32_t k = 0; k < n_; k++) {
      const float v = med5(k);
      mn = min(mn, v); mx = max(mx, v); sum += v; sum2 += (double)v * v;
    }
    const double mean = sum / n_;
    const double var = sum2 / n_ - mean * mean;
    Stats s{mn, mx, (float)mean, (float)sqrt(var > 0 ? var : 0)};
    Status st = Status::Ok;
    if (s.maxMv - s.minMv < cfg::kAdcFlatP2pMv) st = Status::Flat;
    else if (s.meanMv < cfg::kAdcMidLowMv || s.meanMv > cfg::kAdcMidHighMv) st = Status::MidpointOut;
    else if (s.minMv <= cfg::kAdcClipLowMv || s.maxMv >= cfg::kAdcClipHighMv) st = Status::Clipping;
    else if (!(factor_ > 0)) st = Status::NotCalibrated;
    if (testForceOn_) st = testForce_;
    stats_ = s;
    status_ = st;
  }

  // Set + persist a factor from a reference reading. `guarded` = set through
  // the guarded calibration command (signal checked: no clipping, midpoint in
  // range, signal above noise) — stored as "<key>_g" = 1. A factor stored by an
  // older firmware (no "_g" key) is reported as reference, NOT verified.
  bool setFactor(float f, bool guarded = false) {
    if (!(f > 0 && f < 100000)) return false;
    Preferences p;
    p.begin("sensorcal", false);
    p.putFloat(key_, f);
    p.putString(srcKey_, "reference");
    char gk[16];
    snprintf(gk, sizeof(gk), "%s_g", key_);
    p.putUChar(gk, guarded ? 1 : 0);
    p.end();
    factor_ = f;
    calibrated_ = true;
    verified_ = guarded;
    return true;
  }

  // New nominal (e.g. another CT model) — used only while no reference calibration is stored.
  void setNominal(float n) {
    if (!(n > 0)) return;
    nominal_ = n;
    if (!calibrated_) factor_ = n;
  }

  bool ok() const { return status_ == Status::Ok; }
  chv::Raw raw() const { return static_cast<chv::Raw>(static_cast<uint8_t>(status_)); }
  Status state() const { return status_; }
  const Stats& stats() const { return stats_; }
  float factor() const { return factor_; }
  bool calibrated() const { return calibrated_; }  // false = nominal rating / none
  bool verified() const { return verified_; }      // reference factor set via the guarded command
  // Wire form of the calibration provenance.
  const char* calSource() const {
    if (calibrated_) return verified_ ? "REFERENCE" : "REFERENCE_UNVERIFIED";
    return factor_ > 0 ? "NOMINAL" : "NONE";
  }
  int pin() const { return pin_; }

  static const char* wire(Status s) {
    switch (s) {
      case Status::Starting: return "STARTING";
      case Status::Ok: return "OK";
      case Status::NotCalibrated: return "NOT_CALIBRATED";
      case Status::Flat: return "FLAT_SIGNAL";
      case Status::MidpointOut: return "MIDPOINT_OUT_OF_RANGE";
      case Status::Clipping: return "CLIPPING";
    }
    return "UNKNOWN";
  }

 private:
  // 5-point median around sample k (edges clamped).
  float med5(uint32_t k) const {
    float v[5];
    for (int j = 0; j < 5; j++) {
      int idx = (int)k + j - 2;
      idx = idx < 0 ? 0 : (idx >= (int)n_ ? (int)n_ - 1 : idx);
      v[j] = buf_[idx];
    }
    for (int i = 1; i < 5; i++)
      for (int j = i; j > 0 && v[j - 1] > v[j]; j--) { const float t = v[j]; v[j] = v[j - 1]; v[j - 1] = t; }
    return v[2];
  }

  const int pin_;
  const char* key_;
  const char* srcKey_;
  float nominal_;
  float factor_ = 0;
  bool calibrated_ = false;
  bool verified_ = false;
  uint16_t buf_[cfg::kWindowSamples];
  uint32_t n_ = 0;
  Stats stats_;
  volatile Status status_ = Status::Starting;
  volatile float testScale_ = 1.0f;
  volatile Status testForce_ = Status::Ok;
  volatile bool testForceOn_ = false;
};

inline bool copyStats(const AdcChannel& c, PinStats& o) {
  const auto& s = c.stats();
  o.minMv = s.minMv; o.maxMv = s.maxMv; o.meanMv = s.meanMv; o.acRmsMv = s.acRmsMv;
  o.factor = c.factor();
  o.calSource = c.calSource();
  return !isnan(s.meanMv);
}

// ZMPT101B → 10k/20k divider → GPIO35.
class AdcVoltageSensor : public VoltageSensor {
 public:
  AdcVoltageSensor() : ch_(cfg::kVoltagePin, "v", "v_src", 0.0f) {}
  const char* name() const override { return "ZMPT101B"; }
  bool simulated() const override { return false; }
  bool begin() override { ch_.begin(); return true; }
  void beginWindow() override { ch_.beginWindow(); }
  float readInstantVolts() override { return ch_.read(); }
  void endWindow() override { ch_.endWindow(); }
  bool healthy() const override { return ch_.ok(); }
  const char* status() const override { return AdcChannel::wire(ch_.state()); }
  chv::Raw rawStatus() const override { return ch_.raw(); }
  bool pinStats(PinStats& o) const override { return copyStats(ch_, o); }
  AdcChannel& channel() { return ch_; }

 private:
  AdcChannel ch_;
};

// SCT-013 with internal burden (1 V rms at rated current), biased at ~1.65 V.
class AdcCurrentSensor : public CurrentSensor {
 public:
  AdcCurrentSensor(int pin, const char* key, const char* srcKey, float nominalAPerV, const char* model)
      : ch_(pin, key, srcKey, nominalAPerV) { strlcpy(model_, model, sizeof(model_)); }
  const char* name() const override { return "SCT-013"; }
  bool simulated() const override { return false; }
  bool begin() override { ch_.begin(); return true; }
  void beginWindow() override { ch_.beginWindow(); }
  float readInstantAmps() override { return ch_.read(); }
  void endWindow() override { ch_.endWindow(); }
  bool healthy() const override { return ch_.ok(); }
  const char* status() const override { return AdcChannel::wire(ch_.state()); }
  const char* ctModel() const override { return model_; }
  chv::Raw rawStatus() const override { return ch_.raw(); }
  bool pinStats(PinStats& o) const override { return copyStats(ch_, o); }
  void setNominalScale(float aPerV, const char* model) override {
    ch_.setNominal(aPerV);
    if (model) strlcpy(model_, model, sizeof(model_));
  }
  AdcChannel& channel() { return ch_; }

 private:
  AdcChannel ch_;
  char model_[16];
};
