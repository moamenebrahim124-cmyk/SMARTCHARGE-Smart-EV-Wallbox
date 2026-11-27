#pragma once
// Contactor-coil interlock — pure C++ (no Arduino), host-tested in
// test/test_coil_interlock.
//
// The relay on GPIO12 switches ONLY the 230 V AC supply of the contactor COIL.
// EV charging current flows through the contactor's main poles, never through
// the relay. This class decides whether the relay output pin may be HIGH.
//
// The output is HIGH only while EVERY condition holds:
//   1. the build allows the relay to drive hardware (RELAY_HW_DISABLED=0),
//   2. the relay logic is ON (RelayLogic: RFID-authorized START, min OFF time, no fault),
//   3. no blocking fault is active,
//   4. the controller loop is alive (heartbeat younger than heartbeatMs),
//   5. a valid measurement window is fresh (younger than measurementStaleMs),
//   6. no simulation / test injection is active,
//   7. the maximum ON time of the build profile has not elapsed (0 = no limit),
//   8. at the OFF→ON transition only: the grid is measured present.
//
// Latching: once the interlock blocks the output while the logic wants it ON
// (any reason: fault, heartbeat lost, stale data, no grid, simulation, max ON
// time), the output stays OFF until the logic itself goes OFF (controller stop / fault / session end). The
// controller sees the coil drop as a contactor-feedback mismatch and trips, so a
// recovered heartbeat or a fresh window can never re-energize the coil on its own.

#include <stdint.h>

enum class CoilBlock : uint8_t {
  None,              // output may be HIGH
  HwDisabled,        // RELAY_HW_DISABLED build: pin always LOW
  LogicOff,          // relay logic is OFF (normal idle)
  Fault,             // blocking fault active
  HeartbeatLost,     // controller loop stalled (latched)
  MeasurementStale,  // no fresh valid measurement window (latched while ON)
  NoGrid,            // grid not measured present at the ON transition
  SimulationActive,  // a simulation / test override is active (latched while ON)
  MaxOnTime,         // build-profile ON-time limit reached (latched)
};

inline const char* wire(CoilBlock b) {
  switch (b) {
    case CoilBlock::None: return "NONE";
    case CoilBlock::HwDisabled: return "HW_DISABLED";
    case CoilBlock::LogicOff: return "LOGIC_OFF";
    case CoilBlock::Fault: return "FAULT";
    case CoilBlock::HeartbeatLost: return "HEARTBEAT_LOST";
    case CoilBlock::MeasurementStale: return "MEASUREMENT_STALE";
    case CoilBlock::NoGrid: return "NO_GRID";
    case CoilBlock::SimulationActive: return "SIMULATION_ACTIVE";
    case CoilBlock::MaxOnTime: return "MAX_ON_TIME";
  }
  return "LOGIC_OFF";
}

struct CoilLimits {
  uint32_t heartbeatMs = 1000;         // controller loop must refresh within this
  uint32_t measurementStaleMs = 2000;  // newest valid window must be younger than this
  uint32_t maxOnMs = 0;                // 0 = no limit
};

struct CoilInputs {
  uint32_t nowMs = 0;
  bool hwEnabled = false;         // build profile allows driving the pin
  bool logicOn = false;           // RelayLogic::isOn()
  bool blockingFault = false;
  uint32_t heartbeatMs = 0;       // time of the last controller-loop refresh
  bool haveWindow = false;        // at least one valid measurement window since boot
  uint32_t lastValidWindowMs = 0; // time of the newest valid window
  bool gridPresent = false;       // measured (debounced) grid presence
  bool simulationActive = false;  // any simulation / test injection active
};

class CoilInterlock {
 public:
  explicit CoilInterlock(CoilLimits l = CoilLimits()) : lim_(l) {}

  /// Evaluates the inputs and returns why the output must be LOW (None = HIGH allowed).
  CoilBlock evaluate(const CoilInputs& in) {
    if (!in.hwEnabled) return drop(CoilBlock::HwDisabled, false);
    if (!in.logicOn) {
      latched_ = CoilBlock::None;  // logic cycled OFF: latch released
      return drop(CoilBlock::LogicOff, false);
    }
    if (latched_ != CoilBlock::None) return drop(latched_, false);
    if (in.blockingFault) return drop(CoilBlock::Fault, true);
    if (age(in.nowMs, in.heartbeatMs) > lim_.heartbeatMs) return drop(CoilBlock::HeartbeatLost, true);
    if (in.simulationActive) return drop(CoilBlock::SimulationActive, true);
    if (!in.haveWindow || age(in.nowMs, in.lastValidWindowMs) > lim_.measurementStaleMs)
      return drop(CoilBlock::MeasurementStale, true);
    if (!on_) {
      // OFF -> ON transition: the coil supply must be measured present.
      if (!in.gridPresent) return drop(CoilBlock::NoGrid, true);
      on_ = true;
      onSinceMs_ = in.nowMs;
    }
    if (lim_.maxOnMs && age(in.nowMs, onSinceMs_) >= lim_.maxOnMs) return drop(CoilBlock::MaxOnTime, true);
    block_ = CoilBlock::None;
    return CoilBlock::None;
  }

  /// Independent guard (timer task): heartbeat check only. Returns true if it
  /// had to drop the output. Safe to call concurrently with evaluate(): it can
  /// only ever move the output to OFF.
  bool guard(uint32_t nowMs, uint32_t heartbeatMs) {
    if (!on_) return false;
    if (age(nowMs, heartbeatMs) <= lim_.heartbeatMs) return false;
    drop(CoilBlock::HeartbeatLost, true);
    return true;
  }

  bool outputOn() const { return on_; }
  CoilBlock lastBlock() const { return block_; }
  CoilBlock latched() const { return latched_; }
  const CoilLimits& limits() const { return lim_; }

 private:
  static uint32_t age(uint32_t now, uint32_t then) { return (uint32_t)(now - then); }
  // latch=true is only used while the logic wants ON: the block then holds
  // until the logic itself goes OFF (no delayed or automatic re-energizing).
  CoilBlock drop(CoilBlock why, bool latch) {
    if (latch && latched_ == CoilBlock::None) latched_ = why;
    on_ = false;
    block_ = why;
    return why;
  }

  CoilLimits lim_;
  volatile bool on_ = false;
  uint32_t onSinceMs_ = 0;
  volatile CoilBlock block_ = CoilBlock::LogicOff;
  volatile CoilBlock latched_ = CoilBlock::None;
};
