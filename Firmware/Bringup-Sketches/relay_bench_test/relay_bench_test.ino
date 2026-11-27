// Phase 3 LOW-VOLTAGE relay bench test (2026-11-27). NOT the wallbox firmware.
//
// Bench set-up (owner): mains DISCONNECTED; contactor coil wires A1/A2
// DISCONNECTED from the relay contacts; relay module powered from a separate
// 5 V supply with GND common to the ESP32.
//
// Driver: GPIO12 -> 1 kOhm -> BC547 base (10 kOhm base->GND); collector -> relay IN
// (low-trigger module). GPIO12 HIGH = relay ON. GPIO12 is a strapping pin and is
// held LOW at reset by the 10 kOhm pull-down.
//
// Behaviour:
//   - First statement of setup(): GPIO12 latched LOW, then output, then LOW.
//     Any reset (EN, power, brown-out, watchdog, panic) returns the pin to an
//     input held LOW by the pull-down -> relay OFF before any code runs.
//   - Nothing switches until a serial command (115200 baud, end with Enter):
//       ON     relay ON  (auto-OFF after 30 s if no OFF arrives - bench safety)
//       OFF    relay OFF
//       CYCLE  5 cycles: 1 s ON / 2 s OFF; any key aborts (relay OFF at once)
//       STATUS print the pin level and counters
//       HELP
//   - An independent esp_timer forces GPIO12 LOW 30 s after every ON.
//   - No Wi-Fi, no sensors, no other GPIO touched.

#include <Arduino.h>
#include <esp_system.h>
#include <esp_timer.h>

constexpr int kRelayPin = 12;
constexpr uint32_t kAutoOffMs = 30000;
constexpr int kCycles = 5;
constexpr uint32_t kCycleOnMs = 1000, kCycleOffMs = 2000;

static esp_timer_handle_t gAutoOff = nullptr;
static volatile bool gOn = false;
static uint32_t gOnCount = 0, gAutoOffs = 0;
static String gLine;

static void pinLow() {
  digitalWrite(kRelayPin, LOW);
  gOn = false;
}

static void autoOffCb(void*) {  // esp_timer task: may only switch OFF
  if (gOn) gAutoOffs++;
  pinLow();
}

static int level() { return digitalRead(kRelayPin); }

static void relayOn(const char* why) {
  esp_timer_stop(gAutoOff);
  digitalWrite(kRelayPin, HIGH);
  gOn = true;
  gOnCount++;
  esp_timer_start_once(gAutoOff, (uint64_t)kAutoOffMs * 1000ULL);
  Serial.printf("[bench] %8lu ms  RELAY ON  (%s)  GPIO12=%d\n", (unsigned long)millis(), why, level());
}

static void relayOff(const char* why) {
  esp_timer_stop(gAutoOff);
  pinLow();
  Serial.printf("[bench] %8lu ms  RELAY OFF (%s)  GPIO12=%d\n", (unsigned long)millis(), why, level());
}

static const char* resetReason() {
  switch (esp_reset_reason()) {
    case ESP_RST_POWERON: return "POWERON";
    case ESP_RST_EXT: return "EXTERNAL";
    case ESP_RST_SW: return "SOFTWARE";
    case ESP_RST_PANIC: return "PANIC";
    case ESP_RST_INT_WDT: return "INT_WDT";
    case ESP_RST_TASK_WDT: return "TASK_WDT";
    case ESP_RST_WDT: return "WDT";
    case ESP_RST_BROWNOUT: return "BROWNOUT";
    case ESP_RST_DEEPSLEEP: return "DEEPSLEEP";
    default: return "OTHER";
  }
}

static void help() {
  Serial.println("[bench] commands: ON | OFF | CYCLE (5 x 1 s ON / 2 s OFF, any key aborts) | STATUS | HELP");
  Serial.printf("[bench] ON auto-OFF after %lu s (independent timer)\n", (unsigned long)(kAutoOffMs / 1000));
}

// Waits ms; returns false (and switches OFF) if a key arrives.
static bool waitOrAbort(uint32_t ms) {
  const uint32_t t0 = millis();
  while (millis() - t0 < ms) {
    if (Serial.available()) {
      while (Serial.available()) Serial.read();
      relayOff("CYCLE aborted by key");
      return false;
    }
    delay(5);
  }
  return true;
}

static void cycle() {
  Serial.printf("[bench] CYCLE start: %d x (%lu ms ON / %lu ms OFF); press any key to abort\n", kCycles,
                (unsigned long)kCycleOnMs, (unsigned long)kCycleOffMs);
  for (int c = 1; c <= kCycles; c++) {
    char why[24];
    snprintf(why, sizeof(why), "CYCLE %d/%d", c, kCycles);
    relayOn(why);
    if (!waitOrAbort(kCycleOnMs)) return;
    relayOff(why);
    if (!waitOrAbort(kCycleOffMs)) return;
  }
  Serial.println("[bench] CYCLE done: relay OFF");
}

static void handle(String cmd) {
  cmd.trim();
  cmd.toUpperCase();
  if (cmd.isEmpty()) return;
  if (cmd == "ON") relayOn("command");
  else if (cmd == "OFF") relayOff("command");
  else if (cmd == "CYCLE") cycle();
  else if (cmd == "STATUS")
    Serial.printf("[bench] STATUS GPIO12=%d relay=%s onCount=%lu autoOffs=%lu uptime=%lu ms\n", level(),
                  gOn ? "ON" : "OFF", (unsigned long)gOnCount, (unsigned long)gAutoOffs, (unsigned long)millis());
  else if (cmd == "HELP") help();
  else Serial.printf("[bench] unknown command '%s'\n", cmd.c_str());
}

void setup() {
  // FIRST: relay OFF. Latch LOW, enable the output, LOW again.
  digitalWrite(kRelayPin, LOW);
  pinMode(kRelayPin, OUTPUT);
  digitalWrite(kRelayPin, LOW);
  gOn = false;

  const esp_timer_create_args_t a = {&autoOffCb, nullptr, ESP_TIMER_TASK, "relayAutoOff", false};
  esp_timer_create(&a, &gAutoOff);

  Serial.begin(115200);
  delay(200);
  Serial.println();
  Serial.println("==================================================");
  Serial.println(" RELAY BENCH TEST (low voltage only) - NOT the wallbox firmware");
  Serial.printf(" reset reason: %s   GPIO12 at boot: %d (expected 0)\n", resetReason(), level());
  Serial.println("==================================================");
  help();
}

void loop() {
  while (Serial.available()) {
    const char ch = (char)Serial.read();
    if (ch == '\n' || ch == '\r') {
      handle(gLine);
      gLine = "";
    } else if (gLine.length() < 32) {
      gLine += ch;
    }
  }
  if (!gOn && digitalRead(kRelayPin) != 0) pinLow();  // belt and braces: never HIGH unless ON
  delay(5);
}
