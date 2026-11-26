#pragma once
// RelayController — the ONLY code allowed to touch the relay GPIO (GPIO12).
//
// Hardware (verified wiring, low voltage only — relay contacts unconnected):
//   GPIO12 -> 1k -> BC547 base; 10k base->GND; emitter->GND; collector->relay IN
//   relay module: 5 V, low-trigger, single channel; GND common with the ESP32.
//   GPIO12 HIGH = transistor ON = relay ON.  GPIO12 LOW = relay OFF.
//
// GPIO12 is the ESP32 flash-voltage strapping pin: it MUST be LOW at reset.
// The external 10k pull-down (and the chip's own reset pull-down) guarantee
// that; any reset (EN, power cycle, brown-out, watchdog) returns the pin to an
// input, so the relay drops OFF in hardware before any code runs.
// NEVER enable an internal pull-up on this pin and never read it as INPUT_PULLUP.

#include <Arduino.h>

#include "../config.h"
#include "../core/RelayLogic.h"

class RelayController {
 public:
  explicit RelayController(uint32_t minOffMs = cfg::kRelayMinOffMs) : logic_(minOffMs) {}

  void begin() {
    // Latch LOW in the output register BEFORE enabling the driver, then LOW
    // again: the pin goes from "input, pulled down" straight to "driven LOW".
    digitalWrite(cfg::kRelayPin, LOW);
    pinMode(cfg::kRelayPin, OUTPUT);
    digitalWrite(cfg::kRelayPin, LOW);
    logic_.boot(millis());
    Serial.printf("[relay] init GPIO%d driven LOW -> relay OFF (min OFF time %lu ms)\n", cfg::kRelayPin,
                  (unsigned long)logic_.minOffMs());
#if RELAY_HW_DISABLED
    Serial.printf("[relay] RELAY_HW_DISABLED=1: GPIO%d held LOW permanently (logic only, contactor never switches)\n",
                  cfg::kRelayPin);
#endif
  }

  static constexpr bool hwDisabled() { return RELAY_HW_DISABLED != 0; }
  // Actual output level written to the pin (false whenever RELAY_HW_DISABLED).
  bool outputHigh() const { return !hwDisabled() && logic_.isOn(); }

  RelayRefusal requestOn(const char* why = "request") {
    const bool was = logic_.isOn();
    const RelayRefusal r = logic_.requestOn(millis());
    apply();
    if (r != RelayRefusal::None) {
      Serial.printf("[relay] ON refused (%s): %s\n", why, wire(r));
    } else if (!was) {
      onSinceMs_ = millis();
      if (hwDisabled())
        Serial.printf("[relay] logic ON (%s) - RELAY_HW_DISABLED, GPIO%d stays LOW\n", why, cfg::kRelayPin);
      else
        Serial.printf("[relay] ON  (%s) GPIO%d=HIGH\n", why, cfg::kRelayPin);
    }
    return r;
  }

  void requestOff(const char* why = "request") {
    if (logic_.requestOff(millis(), why)) Serial.printf("[relay] OFF (%s) GPIO%d=LOW\n", why, cfg::kRelayPin);
    apply();
  }

  void forceOff(const char* reason) {
    if (logic_.forceOff(millis(), reason)) Serial.printf("[relay] FORCED OFF (%s) GPIO%d=LOW\n", reason, cfg::kRelayPin);
    apply();
  }

  void setFault(bool active) {
    if (active == logic_.faultActive()) return;
    if (logic_.setFault(active, millis())) Serial.printf("[relay] FORCED OFF (fault) GPIO%d=LOW\n", cfg::kRelayPin);
    apply();
  }

  bool isOn() const { return logic_.isOn(); }
  uint32_t onForMs() const { return logic_.isOn() ? millis() - onSinceMs_ : 0; }
  bool faultActive() const { return logic_.faultActive(); }
  const char* lastReason() const { return logic_.lastReason(); }

 private:
  // The ONLY write to the relay pin after begin(). With RELAY_HW_DISABLED it
  // can only ever write LOW.
#if RELAY_HW_DISABLED
  void apply() { digitalWrite(cfg::kRelayPin, LOW); }
#else
  void apply() { digitalWrite(cfg::kRelayPin, outputHigh() ? HIGH : LOW); }
#endif
  RelayLogic logic_;
  uint32_t onSinceMs_ = 0;
};
