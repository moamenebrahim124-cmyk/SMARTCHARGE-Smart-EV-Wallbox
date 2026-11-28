#pragma once
// Shared domain types. Wire names MUST match the app's models
// (smartcharge/lib/models/*.dart) and docs/ESP32_PROTOCOL.md.

#include <Arduino.h>

enum class ChargingState : uint8_t {
  Idle, AuthRequired, Authenticating, Ready, Charging, Paused, GridOff, Fault, Completed
};

inline const char* wire(ChargingState s) {
  switch (s) {
    case ChargingState::Idle: return "IDLE";
    case ChargingState::AuthRequired: return "AUTH_REQUIRED";
    case ChargingState::Authenticating: return "AUTHENTICATING";
    case ChargingState::Ready: return "READY";
    case ChargingState::Charging: return "CHARGING";
    case ChargingState::Paused: return "PAUSED";
    case ChargingState::GridOff: return "GRID_OFF";
    case ChargingState::Fault: return "FAULT";
    case ChargingState::Completed: return "COMPLETED";
  }
  return "FAULT";
}

enum class RfidState : uint8_t { Ready, Authenticated, Denied, Error };
inline const char* wire(RfidState s) {
  switch (s) {
    case RfidState::Ready: return "READY";
    case RfidState::Authenticated: return "AUTHENTICATED";
    case RfidState::Denied: return "DENIED";
    case RfidState::Error: return "ERROR";
  }
  return "ERROR";
}

// Fault bit flags.
enum Fault : uint16_t {
  F_NONE = 0,
  F_VOLTAGE_SENSOR = 1 << 0,
  F_CURRENT_SENSOR = 1 << 1,
  F_INVALID_MEASUREMENT = 1 << 2,
  F_CONTACTOR = 1 << 3,
  F_OVERCURRENT = 1 << 4,
  F_VOLTAGE_OUT_OF_RANGE = 1 << 5,
  F_FREQUENCY_OUT_OF_RANGE = 1 << 6,
  F_RFID_READER = 1 << 7,
  F_SENSOR_FAULT = 1 << 8,  // sustained implausible measurement windows (real sensors)
  F_CONTACTOR_WELDED = 1 << 9,  // current while the contactor is commanded OPEN (core/WeldedDetector.h)
};
constexpr uint16_t kAllFaults[] = {F_VOLTAGE_SENSOR, F_CURRENT_SENSOR, F_INVALID_MEASUREMENT, F_CONTACTOR,
                                   F_OVERCURRENT, F_VOLTAGE_OUT_OF_RANGE, F_FREQUENCY_OUT_OF_RANGE, F_RFID_READER, F_SENSOR_FAULT,
                                   F_CONTACTOR_WELDED};
// Faults that do not block charging.
constexpr uint16_t kNonBlockingFaults = F_RFID_READER;
// Latched faults that CLEAR_FAULTS may reset once the cause is gone.
constexpr uint16_t kLatchedFaults = F_OVERCURRENT | F_INVALID_MEASUREMENT | F_CONTACTOR_WELDED;

inline const char* wire(Fault f) {
  switch (f) {
    case F_VOLTAGE_SENSOR: return "VOLTAGE_SENSOR";
    case F_CURRENT_SENSOR: return "CURRENT_SENSOR";
    case F_INVALID_MEASUREMENT: return "INVALID_MEASUREMENT";
    case F_CONTACTOR: return "CONTACTOR";
    case F_OVERCURRENT: return "OVERCURRENT";
    case F_VOLTAGE_OUT_OF_RANGE: return "VOLTAGE_OUT_OF_RANGE";
    case F_FREQUENCY_OUT_OF_RANGE: return "FREQUENCY_OUT_OF_RANGE";
    case F_RFID_READER: return "RFID_READER";
    case F_SENSOR_FAULT: return "SENSOR_FAULT";
    case F_CONTACTOR_WELDED: return "CONTACTOR_WELDED";
    default: return "UNKNOWN";
  }
}
inline uint16_t faultFromWire(const char* s) {
  if (!s) return 0;
  for (uint16_t f : kAllFaults) if (strcmp(s, wire(static_cast<Fault>(f))) == 0) return f;
  return 0;
}

enum class SessionStatus : uint8_t { Active, Completed, StoppedByUser, AutoStopped, GridLoss, Fault, CommLoss };
inline const char* wire(SessionStatus s) {
  switch (s) {
    case SessionStatus::Active: return "ACTIVE";
    case SessionStatus::Completed: return "COMPLETED";
    case SessionStatus::StoppedByUser: return "STOPPED_BY_USER";
    case SessionStatus::AutoStopped: return "AUTO_STOPPED";
    case SessionStatus::GridLoss: return "GRID_LOSS";
    case SessionStatus::Fault: return "FAULT";
    case SessionStatus::CommLoss: return "COMM_LOSS";
  }
  return "COMPLETED";
}

enum class Severity : uint8_t { Info, Success, Warning, Critical };
inline const char* wire(Severity s) {
  switch (s) {
    case Severity::Info: return "INFO";
    case Severity::Success: return "SUCCESS";
    case Severity::Warning: return "WARNING";
    case Severity::Critical: return "CRITICAL";
  }
  return "INFO";
}

// Command rejection reasons (app: CommandRejection).
enum class Reject : uint8_t { None, NotAuthorized, GridUnavailable, SensorFault, ActiveFault, InvalidState, Busy, Unsupported, BadRequest, StaleAuthorization, Duplicate, HouseLoadHigh, HouseCtUnavailable, Undervoltage, Offline, MinSwitchInterval };
inline const char* wire(Reject r) {
  switch (r) {
    case Reject::None: return "";
    case Reject::NotAuthorized: return "NOT_AUTHORIZED";
    case Reject::GridUnavailable: return "GRID_UNAVAILABLE";
    case Reject::SensorFault: return "SENSOR_FAULT";
    case Reject::ActiveFault: return "ACTIVE_FAULT";
    case Reject::InvalidState: return "INVALID_STATE";
    case Reject::Busy: return "BUSY";
    case Reject::Unsupported: return "UNSUPPORTED";
    case Reject::BadRequest: return "UNKNOWN";
    case Reject::StaleAuthorization: return "STALE_AUTHORIZATION";
    case Reject::Duplicate: return "DUPLICATE";
    case Reject::HouseLoadHigh: return "HOUSE_LOAD_HIGH";
    case Reject::HouseCtUnavailable: return "HOUSE_CT_UNAVAILABLE";
    case Reject::Undervoltage: return "UNDERVOLTAGE";  // supply below the UV stop threshold (Run 6)
    case Reject::Offline: return "OFFLINE";            // remote command while the link is OFFLINE/RECONNECTED (Run 6)
    case Reject::MinSwitchInterval: return "MIN_SWITCH_INTERVAL";  // contactor minimum OFF time (fw 1.7.0)
  }
  return "UNKNOWN";
}

// One processed measurement window (what the app receives).
// NAN = not trustworthy → serialized as null.
struct Measurement {
  uint32_t atMs = 0;
  float voltageV = NAN;
  float currentA = NAN;
  float powerW = NAN;
  float frequencyHz = NAN;
  float powerFactor = NAN;
  bool voltageValid = false;
  bool currentValid = false;
  bool gridPresent = false;
  // Optional household-main CT (METER_ADC, GPIO36). Informational only.
  float houseCurrentA = NAN;
  float housePowerW = NAN;
  bool houseCurrentValid = false;
  // Plausibility (real sensors): an invalid window (sensor status not OK, or
  // frequency outside cfg::kFreqMin/MaxHz with grid present) carries no usable
  // values and must not feed any protection. sensorFault = sustained invalid
  // data (debounced in the MeasurementEngine).
  // windowValid = BOTH channels valid (power / PF / energy usable). Kept for
  // the anomaly task and v1 consumers. Per-channel validity (2026-11-17,
  // metering/ChannelValidity.h): an invalid channel carries NAN, the other
  // channel keeps its value.
  bool windowValid = true;
  // Supervision may use this window (stale-data timer, coil interlock): every
  // INSTALLED channel valid. Without a voltage sensor = the current channel valid.
  bool supervisionValid = false;
  bool voltageInstalled = true;
  // CT_NOISE_FILTER: current below the measured noise floor (0 A used internally,
  // never reported as a measured value) and CT bias far from the boot zero.
  bool currentBelowNoiseFloor = false;
  float currentFiltA = NAN;     // v1.8.0: 50 Hz + odd-harmonic current, before the gate (diagnostic)
  float syncHz = NAN;           // v1.8.0: frequency the harmonic filter used (ZMPT or 50 Hz fallback)
  bool currentCalRequired = false;  // v1.8.0: idle floor above 1.0 A -> "Calibration required"
  float currentRawA = NAN;  // v1.8.0: raw window RMS before filter / noise gate (diagnostic, never used for control)
  // Voltage channel (fw 1.7.1): why the window is / is not mains (chv::MainsReason)
  // and, when NO_AC, the noise-equivalent volts (diagnostic only, never shown as V).
  uint8_t mainsReason = 1;  // BELOW_THRESHOLD until the first window
  float vNoiseEquivalentV = NAN;
  bool ctBiasDrift = false;
  bool sensorFault = false;     // aggregate: either channel fault (debounced, real sensors)
  bool voltageFault = false;    // voltage channel: sustained invalid (debounced) / simulated failure
  bool currentFault = false;    // current channel: sustained invalid (debounced) / simulated failure
  uint8_t voltageState = 3;     // chv::State (3 = STARTING)
  uint8_t currentState = 3;
  char invalidReason[48] = {0};
};
