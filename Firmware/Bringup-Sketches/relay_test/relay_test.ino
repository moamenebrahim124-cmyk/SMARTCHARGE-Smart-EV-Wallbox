// Standalone relay test (LOW VOLTAGE ONLY — relay contacts unconnected).
//
// Wiring: GPIO12 -> 1k -> BC547 base; 10k base->GND; emitter->GND;
//         collector -> relay IN (5 V low-trigger module, common GND).
//         GPIO12 HIGH = relay ON, LOW = relay OFF.
// GPIO12 is a strapping pin: it must be LOW at reset (10k pull-down).
// No internal pull-up is ever enabled on GPIO12.
//
// Serial 115200: prints every switch with a timestamp.
// Send 'x' to stop the test with the relay OFF.
//
// Build with -DBOOT_TEST=1 for the boot-robustness test: the relay stays OFF
// permanently (any click = fault) and every boot prints reset reason, boot
// counter, strap register and the GPIO12 level sampled before any code
// touches the pin.

#include <Arduino.h>
#include <esp_attr.h>
#include <esp_system.h>
#include <soc/gpio_reg.h>

#ifndef BOOT_TEST
#define BOOT_TEST 0
#endif

RTC_NOINIT_ATTR static uint32_t bootMagic, bootCount;  // survives EN/reset, cleared by power-off

static const char* resetReason() {
  switch (esp_reset_reason()) {
    case ESP_RST_POWERON: return "POWER-ON";
    case ESP_RST_EXT: return "EXT (EN pin)";
    case ESP_RST_SW: return "SOFTWARE";
    case ESP_RST_PANIC: return "PANIC";
    case ESP_RST_INT_WDT: return "INT WATCHDOG";
    case ESP_RST_TASK_WDT: return "TASK WATCHDOG";
    case ESP_RST_WDT: return "OTHER WATCHDOG";
    case ESP_RST_BROWNOUT: return "BROWN-OUT";
    default: return "OTHER";
  }
}

constexpr int kRelayPin = 12;
constexpr uint32_t kOnMs = 2000, kOffMs = 2000;

static bool on = false;
static bool stopped = false;
static uint32_t lastSwitchMs = 0;
static uint32_t cycles = 0;
static int bootLevel = -1;
static uint32_t bootStrap = 0;

static void setRelay(bool v) {
  on = v;
  digitalWrite(kRelayPin, v ? HIGH : LOW);
  lastSwitchMs = millis();
  Serial.printf("[%8lu ms] RELAY %s  (GPIO12=%s)%s\n", (unsigned long)lastSwitchMs, v ? "ON " : "OFF",
                v ? "HIGH" : "LOW", v ? "" : "");
}

void setup() {
  // Read the pin BEFORE touching it: after reset it is an input, held LOW by
  // the 10k pull-down. (No pull-up/pull-down is configured here.)
  const int levelAtBoot = digitalRead(kRelayPin);
  digitalWrite(kRelayPin, LOW);   // latch LOW before enabling the output driver
  pinMode(kRelayPin, OUTPUT);
  digitalWrite(kRelayPin, LOW);

  Serial.begin(115200);
  delay(300);
  const uint32_t strap = REG_READ(GPIO_STRAP_REG);
  bootLevel = levelAtBoot;
  bootStrap = strap;
  if (bootMagic != 0xB007B007) {
    bootMagic = 0xB007B007;
    bootCount = 0;
  }
  bootCount++;
  Serial.println("\n===== RELAY TEST (GPIO12, low voltage only) =====");
  Serial.printf("BOOT #%lu since power-on, reset reason: %s\n", (unsigned long)bootCount, resetReason());
  Serial.printf("strap reg 0x%02lX: GPIO12(MTDI)=%lu  (must be 0 -> 3.3 V flash)\n", (unsigned long)strap,
                (unsigned long)((strap >> 5) & 1));
  Serial.printf("GPIO12 level at boot (input, external pull-down): %d  (must be 0 = relay OFF)\n", levelAtBoot);
  if (BOOT_TEST) {
    Serial.printf("BOOT-TEST mode: relay held OFF permanently. RESULT strap=%s gpio12_at_boot=%s\n",
                  ((strap >> 5) & 1) == 0 ? "OK" : "FAIL", levelAtBoot == 0 ? "LOW(OFF)" : "HIGH(FAIL)");
    stopped = true;
  }
  Serial.printf("Toggling: ON %lu ms / OFF %lu ms. Send 'x' to stop with the relay OFF.\n", (unsigned long)kOnMs,
                (unsigned long)kOffMs);
  setRelay(false);
}

void loop() {
  if (Serial.available() && Serial.read() == 'x' && !stopped) {
    stopped = true;
    setRelay(false);
    Serial.printf("STOPPED after %lu cycles - relay OFF (GPIO12 LOW)\n", (unsigned long)cycles);
  }
  if (stopped) {
    // Boot-test: repeat the boot report so it can be read after a USB power
    // cycle (the port re-enumerates after the one-time boot banner).
    static uint32_t lastReport = 0;
    if (BOOT_TEST && millis() - lastReport >= 2000) {
      lastReport = millis();
      Serial.printf("[report] uptime=%lu ms reason=%s strap=%s gpio12_at_boot=%s relay=%s\n", (unsigned long)millis(),
                    resetReason(), ((bootStrap >> 5) & 1) == 0 ? "OK" : "FAIL", bootLevel == 0 ? "LOW(OFF)" : "HIGH(FAIL)",
                    digitalRead(kRelayPin) ? "ON(FAIL)" : "OFF");
    }
    delay(50);
    return;
  }
  const uint32_t now = millis();
  if (!on && now - lastSwitchMs >= kOffMs) {
    setRelay(true);
  } else if (on && now - lastSwitchMs >= kOnMs) {
    setRelay(false);
    cycles++;
  }
  delay(5);
}
