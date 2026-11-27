#pragma once
// ContactorController implementation used by every build: the controller's
// contactor command drives the REAL relay on GPIO12 (via RelayController),
// which switches ONLY the contactor coil supply.
//
// Contactor feedback: no auxiliary contact is fitted.
//   default build (RELAY_HW_DISABLED=1): the coil is never energized, so the
//     contactor and its feedback are SIMULATED (SimulatedContactor / plant), which
//     keeps the Simulator, e2e tests and fault injection working.
//   relay-live builds (DEMO_MODE / MAINS_COMMISSIONED): feedback is INFERRED from
//     the actual coil output (RelayController::outputHigh()). The simulated plant is
//     NOT consulted, so no simulation state can make the controller believe the
//     contactor is open/closed. If the coil interlock drops the output while the
//     controller still commands it closed, the controller sees a feedback
//     mismatch (CONTACTOR fault) and ends the session. Welded contacts are
//     detected separately from the measured current (core/WeldedDetector.h).
//
// Every OPEN path of the WallboxController (boot, STOP, card-tap stop, faults,
// grid loss, authorization expiry, session end) therefore switches the coil OFF.
// The coil can only be switched ON from startCharging()/resumeCharging() and the
// automatic resume path, i.e. after RFID authorization + START bound to it.

#include "../sim/SimulatedHardware.h"
#include "Interfaces.h"
#include "RelayController.h"

class RelayDrivenContactor : public ContactorController {
 public:
  RelayDrivenContactor(SimulatedContactor& sim, RelayController& relay) : sim_(sim), relay_(relay) {}

  bool simulated() const override { return !RELAY_LIVE; }

  void begin() override {
    relay_.forceOff("contactor begin");
    sim_.begin();
  }

  void command(bool close) override {
    if (close) {
      // Refused while a fault is active or within the minimum OFF time:
      // the contactor then stays open and the controller sees no feedback.
      if (relay_.requestOn("START") != RelayRefusal::None) {
        sim_.command(false);
        return;
      }
    } else {
      relay_.requestOff("contactor open");
    }
    sim_.command(close);
  }

  bool commanded() const override { return sim_.commanded() && relay_.isOn(); }
#if RELAY_LIVE
  bool feedbackClosed() const override { return relay_.outputHigh(); }  // INFERRED from the coil output
#else
  bool feedbackClosed() const override { return sim_.feedbackClosed() && relay_.isOn(); }  // SIMULATED
#endif

 private:
  SimulatedContactor& sim_;
  RelayController& relay_;
};
