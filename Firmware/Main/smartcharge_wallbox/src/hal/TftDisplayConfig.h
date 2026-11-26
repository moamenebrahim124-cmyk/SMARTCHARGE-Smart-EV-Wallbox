#pragma once
// Verified TFT display configuration (Phase 1 hardware test, 2026-10-02).
// Used by ui/DisplayUi (only when DISPLAY_TFT=1).
//
// Panel:  2.8" UNO-style shield, ILI9341-compatible controller, 240x320,
//         8-bit parallel (i8080) via 74HC245 buffers (U2/U3) on the shield's
//         own 3.3 V regulator (U5); shield 5V from an external 5 V supply,
//         GND common with the ESP32.
// Verified: tft_pins PASS, slow RAMRD 5/5, readPixel() 5/5, visual PASS
//           (colours correct, not mirrored, correct orientation).
//
// Wiring (black ESP32 labels). D0 moved GPIO12 -> GPIO21: GPIO12 is the
// flash-voltage strap and the powered shield held it HIGH at reset.
//   LCD_RST=32 LCD_CS=33 LCD_RS=15 LCD_WR=4 LCD_RD=2
//   LCD_D0..D7 = 21,13,26,25,17,16,27,14   (GPIO12 unconnected)
//
// Notes for integration:
// - The shield's resistive touch panel shares bus lines (XP=D0, XM=RS,
//   YP=CS, YM=D1): D0-RS ~4.7k, CS-D1 ~639R. Expected, not a fault.
// - GPIO15 (RS) may be low at reset: only silences the ROM boot banner.
// - GPIO16/17 are TFT data lines: do NOT use UART2 on them.
// - TFT pins use ADC2 pins; measurement inputs must stay on ADC1 (34-39).
// - Do not burn the VDD_SDIO eFuse (not needed: GPIO12 is off the TFT bus; only the relay driver uses it, 10k pull-down).

#include <LovyanGFX.hpp>

#include "TftPins.h"  // kRst/kCs/kRs/kWr/kRd/kData (host-testable)

namespace tftcfg {
constexpr uint32_t kFreqWrite = 10000000;  // 10 MHz (jumper wires + buffers)
constexpr int kWidth = 240, kHeight = 320;
// Default rotation 1 (MADCTL MV|MX) is mirrored left-right on this shield;
// offset 6 maps rotation 1 to MV|MX|MY.
constexpr int kOffsetRotation = 6;
constexpr int kRotation = 1;  // landscape 320x240, verified orientation
}  // namespace tftcfg

// LovyanGFX's ESP32 Bus_Parallel8 read path keeps the data pins driven by I2S
// while reading (the ESP32 reads back its own last command byte, and drives
// against the panel) and its RD strobe (~60 ns) is shorter than the ILI9341
// frame-memory read access time (355 ns). This bus releases the data pins for
// the read and uses ~1 us RD strobes. Writes are unchanged.
class TftSafeReadBus : public lgfx::Bus_Parallel8 {
 public:
  void beginRead() override {
    flush();
    wait();
    for (int p : tftcfg::kData) GPIO.func_out_sel_cfg[p].oen_sel = 1;  // OE from GPIO_ENABLE...
    GPIO.enable_w1tc = dataMask();                                        // ...off: pads are inputs
    Bus_Parallel8::beginRead();                                           // RS high, RD low
  }
  void endRead() override {
    Bus_Parallel8::endRead();  // RD high, RS back to I2S
    GPIO.enable_w1ts = dataMask();
    for (int p : tftcfg::kData) GPIO.func_out_sel_cfg[p].oen_sel = 0;  // OE from I2S again
  }
  uint32_t readData(uint_fast8_t bit_length) override {
    uint32_t res = 0;
    slowRead(reinterpret_cast<uint8_t*>(&res), (bit_length + 7) >> 3);
    return res;
  }
  bool readBytes(uint8_t* dst, uint32_t length, bool) override {
    slowRead(dst, length);
    return true;
  }
  void readPixels(void* dst, lgfx::pixelcopy_t* param, uint32_t length) override {
    uint32_t regbuf[8];
    const auto bytes = param->src_bits >> 3;
    const uint32_t limit = (bytes == 2) ? 16 : 10;
    param->src_data = regbuf;
    int32_t dstindex = 0;
    do {
      const uint32_t len2 = (limit > length) ? length : limit;
      length -= len2;
      slowRead(reinterpret_cast<uint8_t*>(regbuf), len2 * bytes);
      param->src_x = 0;
      dstindex = param->fp_copy(dst, dstindex, dstindex + len2, param);
    } while (length);
  }

 private:
  static uint32_t dataMask() {
    uint32_t m = 0;
    for (int p : tftcfg::kData) m |= 1ul << p;  // all data pins are < 32
    return m;
  }
  // RD is already low on entry (beginRead); each byte: wait, sample, RD high, RD low.
  static void slowRead(uint8_t* dst, uint32_t length) {
    while (length--) {
      delayMicroseconds(1);
      const uint32_t in = GPIO.in;
      uint8_t v = 0;
      for (int i = 0; i < 8; i++) v |= ((in >> tftcfg::kData[i]) & 1) << i;
      GPIO.out_w1ts = 1ul << tftcfg::kRd;
      delayMicroseconds(1);
      GPIO.out_w1tc = 1ul << tftcfg::kRd;
      *dst++ = v;
    }
  }
};

// Verified device: ILI9341, 8-bit parallel on I2S0, readable via TftSafeReadBus.
class TftDisplay : public lgfx::LGFX_Device {
  lgfx::Panel_ILI9341 panel_;
  TftSafeReadBus bus_;

 public:
  TftDisplay() {
    auto b = bus_.config();
    b.i2s_port = I2S_NUM_0;
    b.freq_write = tftcfg::kFreqWrite;
    b.pin_wr = tftcfg::kWr;
    b.pin_rd = tftcfg::kRd;
    b.pin_rs = tftcfg::kRs;
    b.pin_d0 = tftcfg::kData[0]; b.pin_d1 = tftcfg::kData[1];
    b.pin_d2 = tftcfg::kData[2]; b.pin_d3 = tftcfg::kData[3];
    b.pin_d4 = tftcfg::kData[4]; b.pin_d5 = tftcfg::kData[5];
    b.pin_d6 = tftcfg::kData[6]; b.pin_d7 = tftcfg::kData[7];
    bus_.config(b);
    panel_.setBus(&bus_);

    auto p = panel_.config();
    p.pin_cs = tftcfg::kCs;
    p.pin_rst = tftcfg::kRst;
    p.pin_busy = -1;
    p.panel_width = tftcfg::kWidth;
    p.panel_height = tftcfg::kHeight;
    p.memory_width = tftcfg::kWidth;
    p.memory_height = tftcfg::kHeight;
    p.offset_x = 0;
    p.offset_y = 0;
    p.offset_rotation = tftcfg::kOffsetRotation;
    p.readable = true;
    p.invert = false;
    p.rgb_order = false;
    p.dlen_16bit = false;
    p.bus_shared = false;
    panel_.config(p);
    setPanel(&panel_);
  }
};
