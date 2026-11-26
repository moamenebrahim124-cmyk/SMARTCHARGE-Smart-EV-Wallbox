#pragma once
// ESP32 side of the edge-AI anomaly module: FreeRTOS task pinned to core 1
// (Wi-Fi/TCP and the metering task run on core 0), one detector step per second.
//
// Hooks (smartcharge_wallbox.ino): begin() in setup(); setInputs() and
// takePauseRequest() from loop() under the controller lock; snapshot() for
// telemetry, TFT and serial. ADVISORY: the task never touches the relay,
// GPIOs or the controller; a pause request (auto-pause, OFF by default, REAL
// source only) is executed by the sketch through WallboxController::pauseCharging().

#include <Arduino.h>

#include <atomic>

#include "../metering/MeasurementEngine.h"
#include "AnomalyDataSource.h"
#include "AnomalyDetector.h"
#include "AnomalyModel.h"
#include "AnomalyPolicy.h"

#define ANOMALY_SOURCE_SIM 0
#define ANOMALY_SOURCE_REAL 1
#ifndef ANOMALY_SOURCE
#define ANOMALY_SOURCE ANOMALY_SOURCE_SIM  // default: replay the flash test stream
#endif

namespace anomaly {

// Live metering windows (~4 per second) aggregated into 1 s frames.
class RealDataSource : public DataSource {
 public:
  explicit RealDataSource(MeasurementEngine& m) : meter_(m) {}
  Source kind() const override { return Source::Real; }
  void setContactor(bool on) { contactor_ = on; }
  void poll();                    // call every ~100 ms: collects new windows
  bool next(Frame& out) override; // closes the current second

 private:
  MeasurementEngine& meter_;
  std::atomic<bool> contactor_{false};
  uint32_t lastAtMs_ = 0;
  int nValid_ = 0, nInvalid_ = 0;
  bool saturated_ = false;
  double sv2_ = 0, si2_ = 0, sh2_ = 0, sp_ = 0, ss_ = 0;
};

struct Snapshot {
  Result r;
  PolicyOutput p;
  Source source = Source::Sim;
  uint32_t frames = 0;
  uint32_t warnings = 0;
  uint32_t pauseRequests = 0;
  uint32_t pausesSuppressedSim = 0;
  uint8_t simExpected = kNormal;  // SIM only: ground-truth label of the replayed frame
  uint32_t stepUs = 0;            // last detector step duration measured on the device (0 until run)
  bool running = false;
};

}  // namespace anomaly

class AnomalyTask {
 public:
  explicit AnomalyTask(MeasurementEngine& m) : real_(m) {}
  void begin();
  // loop(): contactor command state (REAL source) and the configured house limit.
  void setInputs(bool contactorCommanded, float houseLimitA);
  // loop(): true once per pause request (only REAL source with ANOMALY_AUTO_PAUSE=1).
  bool takePauseRequest() { return pendingPause_.exchange(false); }
  anomaly::Snapshot snapshot();
  static constexpr anomaly::Source kSource = ANOMALY_SOURCE == ANOMALY_SOURCE_REAL ? anomaly::Source::Real : anomaly::Source::Sim;

 private:
  static void entry(void* self) { static_cast<AnomalyTask*>(self)->run(); }
  void run();

  anomaly::RealDataSource real_;
  anomaly::SimDataSource sim_;
  anomaly::Detector det_;
  anomaly::Policy policy_;
  std::atomic<bool> pendingPause_{false};
  std::atomic<float> houseLimitA_{40.0f};
  portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
  anomaly::Snapshot snap_;
};
