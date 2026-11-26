#pragma once
// Simulated hardware for the software integration phase.
//
// The simulated sensors produce *instantaneous waveforms* (v(t), i(t)) from a
// small physical model, so the real signal-processing chain (DC removal, RMS,
// P = mean(v·i), PF = P/S, zero-crossing frequency, energy integration) runs
// unchanged on the ESP32. Only the source of the samples differs from the
// final ZMPT101B / SCT-013 + ADC implementation.
//
// SAFETY: no GPIO is touched by any class in this file.

#include "../hal/Interfaces.h"

// The simulated "outside world": household grid + vehicle load.
class SimulatedPlant {
 public:
  void begin();
  // Advance slow dynamics (called from the main loop).
  void update(uint32_t dtMs, bool currentFlowPath);

  // Test controls.
  void setGrid(bool on) { gridOn_ = on; }
  bool gridOn() const { return gridOn_; }
  void setDemandA(float a) { demandA_ = constrain(a, 0.0f, 32.0f); }
  float demandA() const { return demandA_; }
  float trueCurrentA() const { return currentA_; }

  // Frozen parameters for one sampling window (consistent waveform).
  struct Window {
    float vPeak, iPeak, omega, phi, theta0;
    uint32_t t0us;
    bool grid;
  };
  // Starts a new sampling window. Both sensors then read the SAME frozen
  // waveform so the v/i phase relation (power factor) is physically exact.
  void beginWindow() { window_ = snapshot(); }
  const Window& window() const { return window_; }

 private:
  Window snapshot();
  Window window_{};
  volatile bool gridOn_ = true;
  volatile float demandA_ = 16.0f;
  volatile float sourceVrms_ = 231.0f;
  volatile float freq_ = 50.0f;
  volatile float currentA_ = 0.0f;
  static constexpr float kSupplyOhm = 0.12f;  // cable + wiring impedance
};

float simNoise(float amplitude);  // cheap zero-mean noise

class SimulatedVoltageSensor : public VoltageSensor {
 public:
  explicit SimulatedVoltageSensor(SimulatedPlant& p) : plant_(p) {}
  const char* name() const override { return "ZMPT101B (simulated)"; }
  bool simulated() const override { return true; }
  bool begin() override { return true; }
  void beginWindow() override { plant_.beginWindow(); }
  float readInstantVolts() override;
  bool healthy() const override { return !fault_; }
  void injectFault(bool f) { fault_ = f; }

 private:
  SimulatedPlant& plant_;
  volatile bool fault_ = false;
};

class SimulatedCurrentSensor : public CurrentSensor {
 public:
  explicit SimulatedCurrentSensor(SimulatedPlant& p) : plant_(p) {}
  const char* name() const override { return "SCT-013 (simulated)"; }
  bool simulated() const override { return true; }
  bool begin() override { return true; }
  // Shares the voltage channel's window (simultaneous sampling).
  float readInstantAmps() override;
  bool healthy() const override { return !fault_; }
  const char* ctModel() const override { return ctModel_; }
  void setCtModel(const char* m) { strlcpy(ctModel_, m, sizeof(ctModel_)); }
  void setNominalScale(float, const char* model) override { if (model) setCtModel(model); }
  void injectFault(bool f) { fault_ = f; }

 private:
  SimulatedPlant& plant_;
  volatile bool fault_ = false;
  char ctModel_[16] = "SCT-013-100";
};

// Relay + contactor. The contactor coil is fed from the grid, so with no grid
// the contactor drops out regardless of the command.
class SimulatedContactor : public ContactorController {
 public:
  explicit SimulatedContactor(SimulatedPlant& p) : plant_(p) {}
  bool simulated() const override { return true; }
  void begin() override { commanded_ = false; }
  void command(bool close) override { commanded_ = close; }
  bool commanded() const override { return commanded_; }
  bool feedbackClosed() const override {
    if (stuck_) return !commanded_;  // simulated welded / not pulling in
    return commanded_ && plant_.gridOn();
  }
  void injectStuck(bool s) { stuck_ = s; }

 private:
  SimulatedPlant& plant_;
  volatile bool commanded_ = false;
  volatile bool stuck_ = false;
};

class SimulatedRfid : public RfidReader {
 public:
  bool simulated() const override { return true; }
  void begin() override {}
  bool poll(RfidScan& out) override;
  bool healthy() const override { return !fault_; }
  // Test hook: behave as if a card was tapped on the reader.
  void present(bool authorizedCard);
  void injectFault(bool f) { fault_ = f; }

  static constexpr const char* kAuthorizedUid = "04:A1:3C:4F:2A";
  static constexpr const char* kUnknownUid = "04:77:10:91:C3";

 private:
  volatile bool pending_ = false;
  char uid_[24] = {0};
  volatile bool fault_ = false;
};

class SimulatedPowerSupply : public PowerSupplyMonitor {
 public:
  explicit SimulatedPowerSupply(SimulatedPlant& p) : plant_(p) {}
  bool simulated() const override { return true; }
  bool onBackup() const override { return !plant_.gridOn(); }

 private:
  SimulatedPlant& plant_;
};
