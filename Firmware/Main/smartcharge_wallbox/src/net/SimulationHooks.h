#pragma once
// Test hooks exposed over REST/serial ONLY in simulated builds. In a real
// hardware build this pointer is null and the endpoints answer 501.

#include "../sim/SimulatedHardware.h"

struct SimulationHooks {
  SimulatedPlant* plant;
  SimulatedVoltageSensor* voltage;  // nullptr when METER_BACKEND == METER_ADC (real sensors)
  SimulatedCurrentSensor* current;  // nullptr when METER_BACKEND == METER_ADC
  SimulatedContactor* contactor;
  SimulatedRfid* rfid;  // nullptr when RFID_BACKEND == RFID_MFRC522 (real reader)

  // Returns false for an unknown fault code.
  bool injectFault(const char* code, bool active) {
    const uint16_t f = faultFromWire(code);
    switch (f) {
      case F_VOLTAGE_SENSOR:
        if (!voltage) return false;  // real sensor: disconnect it to test this fault
        voltage->injectFault(active);
        return true;
      case F_CURRENT_SENSOR:
        if (!current) return false;
        current->injectFault(active);
        return true;
      case F_CONTACTOR: contactor->injectStuck(active); return true;
      case F_RFID_READER:
        if (!rfid) return false;  // real reader: unplug it to test this fault
        rfid->injectFault(active);
        return true;
      default: return false;
    }
  }
  void clearAll() {
    if (voltage) voltage->injectFault(false);
    if (current) current->injectFault(false);
    contactor->injectStuck(false);
    if (rfid) rfid->injectFault(false);
  }
};
