#pragma once
// Low-voltage bench stage: the controller's contactor command drives the REAL
// relay on GPIO12 (via RelayController); the contactor itself, its coil
// supply and its feedback stay SIMULATED (relay contacts unconnected, no 230 V).
//
// Every existing OPEN path of the WallboxController (boot, STOP, card-tap stop,
// faults, grid loss, authorization expiry, session end) therefore switches the
// relay OFF. The relay can only switch ON from startCharging()/resumeCharging(),
// i.e. after RFID authorization + an explicit START bound to that authorization.

#include "../sim/SimulatedHardware.h"
#include "Interfaces.h"
#include "RelayController.h"

class RelayDrivenContactor : public ContactorController {
 public:
  RelayDrivenContactor(SimulatedContactor& sim, RelayController& relay) : sim_(sim), relay_(relay) {}

  bool simulated() const override { return true; }  // contactor + mains simulated; relay is real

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
  bool feedbackClosed() const override { return sim_.feedbackClosed() && relay_.isOn(); }

 private:
  SimulatedContactor& sim_;
  RelayController& relay_;
};
