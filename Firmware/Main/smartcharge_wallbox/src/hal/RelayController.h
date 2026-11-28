#pragma once
// RelayController — the ONLY code allowed to touch the relay GPIO (GPIO12).
//
// What it switches: the relay contacts switch ONLY the AC supply of the
// contactor COIL. EV charging current flows through the contactor's main
// poles and never through this relay.
//
// Driver (verified wiring, low voltage):
//   GPIO12 -> 1k -> BC547 base; 10k base->GND; emitter->GND; collector->relay IN
//   relay module: 5 V, low-trigger, single channel; GND common with the ESP32.
//   GPIO12 HIGH = transistor ON = relay ON = coil energized.  GPIO12 LOW = OFF.
//
// GPIO12 is the ESP32 flash-voltage strapping pin: it MUST be LOW at reset.
// The external 10k pull-down (and the chip's own reset pull-down) guarantee
// that; any reset (EN, power cycle, brown-out, watchdog) returns the pin to an
// input, so the relay drops OFF in hardware before any code runs.
// NEVER enable an internal pull-up on this pin and never read it as INPUT_PULLUP.
//
// Two layers decide the pin level:
//   RelayLogic    (core/RelayLogic.h)    — what the controller asked for: ON only
//                                           after an RFID-authorized START, min OFF
//                                           time, refused while a fault is active.
//   CoilInterlock (core/CoilInterlock.h) — whether the coil MAY be energized right
//                                           now: build profile, faults, loop heartbeat,
//                                           fresh measurement, grid, simulation, max ON.
// pin HIGH  <=>  logic ON  AND  interlock permits.
//
// loop() must call service() every iteration. An independent esp_timer guard
// (every kCoilGuardPeriodMs) forces the pin LOW if service() has not run for
// kCoilHeartbeatMs (stalled loop / deadlock) — long before the task watchdog.

#include <Arduino.h>
#include <esp_timer.h>

#include "../config.h"
#include "../core/CoilInterlock.h"
#include "../core/RelayLogic.h"

class RelayController {
 public:
  explicit RelayController(uint32_t minOffMs = cfg::kRelayMinOffMs)
      : logic_(minOffMs), lock_(CoilLimits{cfg::kCoilHeartbeatMs, cfg::kMeasurementStaleMs, maxOnForProfile()}) {}

  void begin() {
    // Latch LOW in the output register BEFORE enabling the driver, then LOW
    // again: the pin goes from "input, pulled down" straight to "driven LOW".
    digitalWrite(cfg::kRelayPin, LOW);
    pinMode(cfg::kRelayPin, OUTPUT);
    digitalWrite(cfg::kRelayPin, LOW);
    logic_.boot(millis());
    heartbeatMs_ = millis();
    Serial.printf("[relay] init GPIO%d driven LOW -> coil OFF (min OFF %lu ms, heartbeat %lu ms, max ON %s)\n",
                  cfg::kRelayPin, (unsigned long)logic_.minOffMs(), (unsigned long)cfg::kCoilHeartbeatMs,
                  maxOnForProfile() ? String(maxOnForProfile() / 1000).c_str() : "none");
#if RELAY_HW_DISABLED
    Serial.printf("[relay] RELAY_HW_DISABLED=1: GPIO%d held LOW permanently (logic only, contactor never switches)\n",
                  cfg::kRelayPin);
#else
    // Independent guard: runs in the esp_timer task, not in loop().
    const esp_timer_create_args_t a = {&RelayController::guardThunk, this, ESP_TIMER_TASK, "coilGuard", false};
    if (esp_timer_create(&a, &guardTimer_) == ESP_OK) {
      esp_timer_start_periodic(guardTimer_, (uint64_t)cfg::kCoilGuardPeriodMs * 1000ULL);
      Serial.printf("[relay] coil guard timer every %lu ms\n", (unsigned long)cfg::kCoilGuardPeriodMs);
    } else {
      Serial.println("[relay] ERROR coil guard timer not created - relay stays LOCKED OFF");
      guardMissing_ = true;
    }
#endif
  }

  static constexpr bool hwDisabled() { return RELAY_HW_DISABLED != 0; }
  // Actual output level written to the pin (false whenever RELAY_HW_DISABLED).
  bool outputHigh() const { return !hwDisabled() && lock_.outputOn(); }

  /// Called by loop() every iteration: refreshes the heartbeat and re-applies the
  /// interlock with the controller's current view of the plant.
  void service(bool blockingFault, bool haveWindow, uint32_t lastValidWindowMs, bool gridPresent, bool simulationActive) {
    const uint32_t now = millis();
    heartbeatMs_ = now;
    in_.blockingFault = blockingFault;
    in_.haveWindow = haveWindow;
    in_.lastValidWindowMs = lastValidWindowMs;
    in_.gridPresent = gridPresent;
    in_.simulationActive = simulationActive;
    apply("service");
  }

  RelayRefusal requestOn(const char* why = "request") {
    const bool was = logic_.isOn();
    const RelayRefusal r = logic_.requestOn(millis());
    if (r != RelayRefusal::None) {
      Serial.printf("[relay] ON refused (%s): %s\n", why, wire(r));
    } else if (!was) {
      onSinceMs_ = millis();
      if (hwDisabled())
        Serial.printf("[relay] logic ON (%s) - RELAY_HW_DISABLED, GPIO%d stays LOW\n", why, cfg::kRelayPin);
      else
        Serial.printf("[relay] logic ON (%s) - coil interlock decides GPIO%d\n", why, cfg::kRelayPin);
    }
    apply(why);
    return r;
  }

  void requestOff(const char* why = "request") {
    if (logic_.requestOff(millis(), why)) Serial.printf("[relay] OFF (%s)\n", why);
    apply(why);
  }

  void forceOff(const char* reason) {
    if (logic_.forceOff(millis(), reason)) Serial.printf("[relay] FORCED OFF (%s)\n", reason);
    apply(reason);
  }

  void setFault(bool active) {
    if (active == logic_.faultActive()) return;
    if (logic_.setFault(active, millis())) Serial.println("[relay] FORCED OFF (fault)");
    in_.blockingFault = active;
    apply("fault");
  }

  bool isOn() const { return logic_.isOn(); }  // logic state (what the controller asked for)
  uint32_t onForMs() const { return logic_.isOn() ? millis() - onSinceMs_ : 0; }
  bool faultActive() const { return logic_.faultActive(); }
  const char* lastReason() const { return logic_.lastReason(); }
  /// Why the coil output is LOW right now ("NONE" while energized).
  const char* blockReason() const { return wire(lock_.lastBlock()); }
  uint32_t guardTrips() const { return guardTrips_; }
  uint32_t lastGuardTripMs() const { return lastGuardTripMs_; }
  uint32_t lastGuardAgeMs() const { return lastGuardAgeMs_; }
  uint32_t heartbeatMs() const { return heartbeatMs_; }

 private:
  static constexpr uint32_t maxOnForProfile() {
    return DEMO_MODE ? cfg::kDemoRelayHardLimitMs : (MAINS_COMMISSIONED ? cfg::kCommissionedMaxOnMs : 0);
  }

  // The ONLY write to the relay pin after begin(). With RELAY_HW_DISABLED it
  // can only ever write LOW.
  void apply(const char* why) {
    in_.nowMs = millis();
    in_.hwEnabled = !hwDisabled() && !guardMissing_;
    in_.logicOn = logic_.isOn();
    in_.heartbeatMs = heartbeatMs_;
#if RELAY_HW_DISABLED
    lock_.evaluate(in_);
    (void)why;
    digitalWrite(cfg::kRelayPin, LOW);
#else
    // Evaluate + write atomically with respect to the guard timer.
    portENTER_CRITICAL(&mux_);
    const bool before = lock_.outputOn();
    const CoilBlock b = lock_.evaluate(in_);
    const bool high = lock_.outputOn();
    digitalWrite(cfg::kRelayPin, high ? HIGH : LOW);
    portEXIT_CRITICAL(&mux_);
    if (high != before) {
      if (high) Serial.printf("[relay] COIL ON  GPIO%d=HIGH (%s)\n", cfg::kRelayPin, why);
      else Serial.printf("[relay] COIL OFF GPIO%d=LOW (%s, interlock %s)\n", cfg::kRelayPin, why, wire(b));
    }
#endif
  }

#if !RELAY_HW_DISABLED
  // esp_timer task context: may only ever drive the pin LOW.
  static void guardThunk(void* self) { static_cast<RelayController*>(self)->guardTick(); }
  void guardTick() {
    portENTER_CRITICAL(&mux_);
    const uint32_t now = millis();
    const uint32_t hb = heartbeatMs_;
    if (lock_.guard(now, hb)) {
      digitalWrite(cfg::kRelayPin, LOW);
      guardTrips_++;
      lastGuardTripMs_ = now;          // v1.8.0: measured inside the guard, not by the caller
      lastGuardAgeMs_ = now - hb;      // heartbeat age at the moment the pin went LOW
    }
    portEXIT_CRITICAL(&mux_);
  }
  esp_timer_handle_t guardTimer_ = nullptr;
  portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
#endif

  RelayLogic logic_;
  CoilInterlock lock_;
  CoilInputs in_;
  volatile uint32_t heartbeatMs_ = 0;
  volatile uint32_t guardTrips_ = 0;
  volatile uint32_t lastGuardTripMs_ = 0, lastGuardAgeMs_ = 0;
  bool guardMissing_ = false;
  uint32_t onSinceMs_ = 0;
};
