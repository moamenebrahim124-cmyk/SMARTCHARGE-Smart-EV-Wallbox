// Host test (2026-11-17): full ESP32 GPIO allocation — answers the "relay on
// GPIO12 = TFT D0?" question with a test instead of a comment.
//   g++ -std=c++14 -I../../smartcharge_wallbox/src test_gpio_map.cpp -o t && ./t
#include <cstdio>

#include "config.h"
#include "hal/TftPins.h"

static int fails = 0, checks = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) fails++;
  std::printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

struct Use { int pin; const char* what; };

int main() {
  const Use uses[] = {
      {tftcfg::kRst, "TFT RST"}, {tftcfg::kCs, "TFT CS"}, {tftcfg::kRs, "TFT RS"}, {tftcfg::kWr, "TFT WR"},
      {tftcfg::kRd, "TFT RD"},   {tftcfg::kData[0], "TFT D0"}, {tftcfg::kData[1], "TFT D1"}, {tftcfg::kData[2], "TFT D2"},
      {tftcfg::kData[3], "TFT D3"}, {tftcfg::kData[4], "TFT D4"}, {tftcfg::kData[5], "TFT D5"}, {tftcfg::kData[6], "TFT D6"},
      {tftcfg::kData[7], "TFT D7"}, {cfg::kRfidSck, "RFID SCK"}, {cfg::kRfidMiso, "RFID MISO"}, {cfg::kRfidMosi, "RFID MOSI"},
      {cfg::kRfidSs, "RFID SS"}, {cfg::kRfidRst, "RFID RST"}, {cfg::kRelayPin, "RELAY"}, {cfg::kCarCtPin, "I_ev ADC"},
      {cfg::kVoltagePin, "V ADC"}, {1, "UART TX"}, {3, "UART RX"},
  };
  const int n = sizeof(uses) / sizeof(uses[0]);

  bool dup = false;
  for (int a = 0; a < n; a++)
    for (int b = a + 1; b < n; b++)
      if (uses[a].pin == uses[b].pin) {
        dup = true;
        std::printf("  conflict: GPIO%d = %s and %s\n", uses[a].pin, uses[a].what, uses[b].what);
      }
  check(!dup, "no GPIO is used twice (TFT, RFID, relay, sensors, UART0)");

  check(tftcfg::kData[0] == 21, "TFT D0 is GPIO21 (moved off GPIO12 in Oct 2026)");
  bool tft12 = false;
  for (int k = 0; k < 8; k++) tft12 |= tftcfg::kData[k] == 12;
  tft12 |= tftcfg::kRst == 12 || tftcfg::kCs == 12 || tftcfg::kRs == 12 || tftcfg::kWr == 12 || tftcfg::kRd == 12;
  check(!tft12, "no TFT signal on GPIO12");
  check(cfg::kRelayPin == 12, "relay driver is the only GPIO12 user (strap pin: 10k pull-down keeps it LOW at reset)");

  // Strapping pins: 0, 2, 5, 12, 15. Documented users: RD=2, SS=5, relay=12, RS=15; GPIO0 unused.
  bool uses0 = false;
  for (int k = 0; k < n; k++) uses0 |= uses[k].pin == 0;
  check(!uses0, "GPIO0 (boot button strap) unused");

  check(cfg::kCarCtPin >= 32 && cfg::kCarCtPin <= 39 && cfg::kVoltagePin >= 32 && cfg::kVoltagePin <= 39,
        "measurement inputs on ADC1 (32-39; ADC2 unusable with Wi-Fi)");
  check(cfg::kCarCtPin >= 34 && cfg::kVoltagePin >= 34, "measurement inputs on input-only pins (34-39)");
  bool flash = false;
  for (int k = 0; k < n; k++) flash |= uses[k].pin >= 6 && uses[k].pin <= 11;
  check(!flash, "GPIO6-11 (SPI flash) unused");
  check(RELAY_HW_DISABLED == 1, "default build keeps the relay hardware-disabled");
  {
    bool clash = false;
    for (int a = 0; a < n; a++) clash |= uses[a].pin == cfg::kHouseCtPin;
    check(cfg::kHouseCtPin == 36 && !clash, "house CT (HOUSE_CT_INSTALLED=1) on GPIO36, not used by anything else");
    check(cfg::kHouseCtPin >= 34 && cfg::kHouseCtPin <= 39, "house CT on an ADC1, input-only pin (ADC2 is unusable with Wi-Fi)");
  }

  std::printf("\n%d checks, %d failure(s)\n", checks, fails);
  return fails ? 1 : 0;
}
