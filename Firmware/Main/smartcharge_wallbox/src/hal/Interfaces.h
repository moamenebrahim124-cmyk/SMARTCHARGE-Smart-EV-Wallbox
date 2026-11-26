#pragma once
// Hardware abstraction layer. The controller, metering and protocol code
// depend ONLY on these interfaces. Swapping simulated → real hardware means
// providing another implementation; nothing above this layer changes and the
// app protocol stays identical.
//
//   Simulated                     Real (in use)
//   SimulatedVoltageSensor   →    AdcVoltageSensor   (hal/AdcSensors.h, ZMPT101B GPIO35)
//   SimulatedCurrentSensor   →    AdcCurrentSensor   (hal/AdcSensors.h, SCT-013-100 GPIO34)
//   SimulatedContactor       →    RelayDrivenContactor (hal/RelayContactor.h; feedback still inferred)
//   SimulatedRfid            →    Mfrc522RfidReader  (hal/Mfrc522RfidReader.*)
//   SimulatedPowerSupply     →    (none fitted)

#include <Arduino.h>

#include "../metering/ChannelValidity.h"

// Last-window statistics at the ADC pin (real sensors only).
struct PinStats {
  float minMv = NAN, maxMv = NAN, meanMv = NAN, acRmsMv = NAN;
  float factor = NAN;              // V or A per 1 V RMS at the pin
  const char* calSource = "NONE";  // REFERENCE | REFERENCE_UNVERIFIED | NOMINAL | NONE
};

// Instantaneous AC voltage in volts (already calibrated, DC-biased is fine:
// the PowerCalculator removes the DC component per window).
class VoltageSensor {
 public:
  virtual ~VoltageSensor() = default;
  virtual const char* name() const = 0;
  virtual bool simulated() const = 0;
  virtual bool begin() = 0;
  virtual void beginWindow() {}          // hook for simulation; no-op for ADC
  virtual float readInstantVolts() = 0;  // v(t)
  virtual void endWindow() {}            // window complete: evaluate health (real sensors)
  virtual bool healthy() const = 0;      // wiring / saturation / plausibility
  virtual const char* status() const { return healthy() ? "OK" : "ERROR"; }
  // Raw window classification (per-channel validity); simulated sensors: OK / ERROR.
  virtual chv::Raw rawStatus() const { return healthy() ? chv::Raw::Ok : chv::Raw::Error; }
  virtual bool pinStats(PinStats&) const { return false; }
};

// Instantaneous AC current in amperes (CT secondary scaled by burden/calibration).
class CurrentSensor {
 public:
  virtual ~CurrentSensor() = default;
  virtual const char* name() const = 0;
  virtual bool simulated() const = 0;
  virtual bool begin() = 0;
  virtual void beginWindow() {}
  virtual float readInstantAmps() = 0;   // i(t)
  virtual void endWindow() {}
  virtual bool healthy() const = 0;
  virtual const char* status() const { return healthy() ? "OK" : "ERROR"; }
  virtual chv::Raw rawStatus() const { return healthy() ? chv::Raw::Ok : chv::Raw::Error; }
  virtual bool pinStats(PinStats&) const { return false; }
  virtual const char* ctModel() const = 0;
  // Nominal scale for an uncalibrated channel (A per V RMS at the pin). Real
  // ADC sensors apply it unless a reference calibration is stored.
  virtual void setNominalScale(float /*aPerV*/, const char* /*model*/) {}
};

// The relay drives ONLY the contactor coil. It never carries EV current.
class ContactorController {
 public:
  virtual ~ContactorController() = default;
  virtual bool simulated() const = 0;
  virtual void begin() = 0;
  virtual void command(bool close) = 0;
  virtual bool commanded() const = 0;
  virtual bool feedbackClosed() const = 0;  // auxiliary contact / inferred
};

struct RfidScan {
  char uid[24];
};

class RfidReader {
 public:
  virtual ~RfidReader() = default;
  virtual bool simulated() const = 0;
  virtual void begin() = 0;
  virtual bool poll(RfidScan& out) = 0;  // true when a card was presented
  virtual bool healthy() const = 0;
  virtual const char* describe() const { return simulated() ? "SIMULATED" : "RFID reader"; }
};

// Low-voltage supply path: tells whether the electronics run from the backup
// battery. The battery NEVER feeds the EV outlet.
class PowerSupplyMonitor {
 public:
  virtual ~PowerSupplyMonitor() = default;
  virtual bool simulated() const = 0;
  virtual bool onBackup() const = 0;
};
