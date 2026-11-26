#pragma once
// TFT bus pin numbers (verified wiring, Phase 1, 2026-10-02). Arduino-free so
// the GPIO allocation can be host-tested (firmware/test/test_gpio_map).
// Values unchanged — moved here from TftDisplayConfig.h on 2026-11-17.
//   LCD_RST=32 LCD_CS=33 LCD_RS=15 LCD_WR=4 LCD_RD=2
//   LCD_D0..D7 = 21,13,26,25,17,16,27,14   (D0 moved GPIO12 -> GPIO21 in Oct 2026;
//   GPIO12 is the flash-voltage strap and is now used ONLY by the relay driver)

namespace tftcfg {
constexpr int kRst = 32, kCs = 33, kRs = 15, kWr = 4, kRd = 2;
constexpr int kData[8] = {21, 13, 26, 25, 17, 16, 27, 14};
}  // namespace tftcfg
