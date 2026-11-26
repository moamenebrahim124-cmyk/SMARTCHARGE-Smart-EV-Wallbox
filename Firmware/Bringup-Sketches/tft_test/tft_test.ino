// EV Wallbox — TFT hardware test (8-bit parallel, i8080), LovyanGFX.
//
// Wiring as built (unchanged):
//   RST=32 CS=33 RS(DC)=15 WR=4 RD=2   D0..D7 = 21,13,26,25,17,16,27,14
//
// Cycles through candidate controllers (ILI9341 first); the one that shows a
// clean screen identifies the panel. D0 moved GPIO12 -> GPIO21: GPIO12 is the
// flash-voltage strap and the powered shield held it HIGH at reset.
// Serial (115200) prints which candidate is on screen.
//
// Optional: build with -DTFT_ONLY=<n> to run a single candidate forever.
// Optional: build with -DTFT_READBACK=1 to enable the RD line (GPIO2) and
// verify full-screen colours with readPixel() (PASS/FAIL per colour).

#include <Arduino.h>
#include <LovyanGFX.hpp>

#ifndef TFT_READBACK
#define TFT_READBACK 0
#endif

namespace pins {
constexpr int RST = 32, CS = 33, RS = 15, WR = 4, RD = 2;
constexpr int D[8] = {21, 13, 26, 25, 17, 16, 27, 14};
}  // namespace pins

struct Candidate {
  const char* name;
  lgfx::Panel_Device* panel;
  uint16_t w, h;  // native portrait size
};

// LovyanGFX's ESP32 Bus_Parallel8 read path keeps the data pins driven by I2S
// during reads (the ESP32 reads back its own last command byte) and its RD
// pulse is ~60 ns, below the ILI9341 frame-memory read access time (355 ns).
// This bus releases the data pins for the read and uses slow RD strobes.
// Writes are unchanged.
class SafeReadBus : public lgfx::Bus_Parallel8 {
 public:
  void beginRead() override {
    flush();
    wait();
    for (int p : pins::D) GPIO.func_out_sel_cfg[p].oen_sel = 1;  // OE from GPIO_ENABLE...
    GPIO.enable_w1tc = dataMask();                                 // ...which is off: pads are inputs
    Bus_Parallel8::beginRead();                                    // RS high, RD low
  }
  void endRead() override {
    Bus_Parallel8::endRead();  // RD high, RS back to I2S
    GPIO.enable_w1ts = dataMask();
    for (int p : pins::D) GPIO.func_out_sel_cfg[p].oen_sel = 0;  // OE from I2S again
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
    for (int p : pins::D) m |= 1ul << p;
    return m;
  }
  // RD is already low on entry (beginRead); each byte: wait, sample, RD high, RD low.
  static void slowRead(uint8_t* dst, uint32_t length) {
    while (length--) {
      delayMicroseconds(1);
      const uint32_t in = GPIO.in;
      uint8_t v = 0;
      for (int i = 0; i < 8; i++) v |= ((in >> pins::D[i]) & 1) << i;
      GPIO.out_w1ts = 1ul << pins::RD;
      delayMicroseconds(1);
      GPIO.out_w1tc = 1ul << pins::RD;
      *dst++ = v;
    }
  }
};

#if TFT_READBACK
static SafeReadBus bus;
#else
static lgfx::Bus_Parallel8 bus;
#endif
static lgfx::Panel_ILI9486 pILI9486;
static lgfx::Panel_ILI9488 pILI9488;
static lgfx::Panel_ST7796 pST7796;
static lgfx::Panel_ILI9481 pILI9481;
static lgfx::Panel_HX8357D pHX8357D;
static lgfx::Panel_HX8357B pHX8357B;
static lgfx::Panel_R61529 pR61529;
static lgfx::Panel_ILI9341 pILI9341;

static Candidate kCandidates[] = {
    {"ILI9486", &pILI9486, 320, 480}, {"ILI9488", &pILI9488, 320, 480}, {"ST7796", &pST7796, 320, 480},
    {"ILI9481", &pILI9481, 320, 480}, {"HX8357D", &pHX8357D, 320, 480}, {"HX8357B", &pHX8357B, 320, 480},
    {"R61529", &pR61529, 320, 480},   {"ILI9341", &pILI9341, 240, 320},
};
constexpr int kCount = sizeof(kCandidates) / sizeof(kCandidates[0]);

static lgfx::LGFX_Device tft;

static void configureBus() {
  auto cfg = bus.config();
  cfg.i2s_port = I2S_NUM_0;
  cfg.freq_write = 10000000;  // conservative for jumper wires + buffer
  cfg.pin_wr = pins::WR;
#if TFT_READBACK
  cfg.pin_rd = pins::RD;
#else
  cfg.pin_rd = -1;            // write-only mode; RD held HIGH in setup()
#endif
  cfg.pin_rs = pins::RS;
  cfg.pin_d0 = pins::D[0]; cfg.pin_d1 = pins::D[1]; cfg.pin_d2 = pins::D[2]; cfg.pin_d3 = pins::D[3];
  cfg.pin_d4 = pins::D[4]; cfg.pin_d5 = pins::D[5]; cfg.pin_d6 = pins::D[6]; cfg.pin_d7 = pins::D[7];
  bus.config(cfg);
}

static void configurePanel(const Candidate& c) {
  auto cfg = c.panel->config();
  cfg.pin_cs = pins::CS;
  cfg.pin_rst = pins::RST;
  cfg.pin_busy = -1;
  cfg.panel_width = c.w;
  cfg.panel_height = c.h;
  cfg.memory_width = c.w;
  cfg.memory_height = c.h;
  cfg.offset_x = 0;
  cfg.offset_y = 0;
  // This 2.8" ILI9341 shield showed a left-right mirrored image with the
  // default mapping (rotation 1 = MADCTL MV|MX). offset_rotation 6 turns
  // rotation 1 into table entry 7 = MV|MX|MY: only the horizontal axis flips.
  cfg.offset_rotation = (c.panel == &pILI9341) ? 6 : 0;
  cfg.readable = TFT_READBACK;
  cfg.invert = false;
  cfg.rgb_order = false;
  cfg.dlen_16bit = false;
  cfg.bus_shared = false;
  c.panel->config(cfg);
  c.panel->setBus(&bus);
}

// Writes known colours and reads them back at several points.
static void readbackTest() {
  struct { const char* name; uint16_t c565; } cols[] = {
      {"RED", 0xF800}, {"GREEN", 0x07E0}, {"BLUE", 0x001F}, {"WHITE", 0xFFFF}, {"BLACK", 0x0000}};
  const int W = tft.width(), H = tft.height();
  const int pts[][2] = {{2, 2}, {W / 2, H / 2}, {W - 3, H - 3}, {W / 3, 2 * H / 3}};
  int pass = 0;
  for (auto& c : cols) {
    tft.fillScreen(c.c565);
    delay(150);
    bool ok = true;
    Serial.printf("[readback] %-5s wrote %04X read", c.name, c.c565);
    for (auto& p : pts) {
      const uint16_t r = tft.readPixel(p[0], p[1]);
      // 18-bit panels return 6 bits/channel; compare after RGB565 quantisation.
      ok &= (r == c.c565);
      Serial.printf(" %04X", r);
    }
    Serial.printf("  -> %s\n", ok ? "PASS" : "FAIL");
    pass += ok;
  }
  Serial.printf("[readback] %d/5 colours PASS\n", pass);
}

static void drawTestScreen(int idx) {
  const Candidate& c = kCandidates[idx];
  tft.setRotation(1);  // landscape
  const int W = tft.width(), H = tft.height();

  // Full-screen colour flashes: a wrong driver usually fails right here.
  const uint32_t flashes[] = {TFT_RED, TFT_GREEN, TFT_BLUE, TFT_WHITE, TFT_BLACK};
  for (uint32_t col : flashes) {
    tft.fillScreen(col);
    delay(250);
  }

  tft.fillScreen(0x0841);  // near-black
  // Header bar.
  tft.fillRect(0, 0, W, 54, 0x05FF);  // electric cyan
  tft.setTextColor(TFT_BLACK);
  tft.setTextDatum(lgfx::middle_center);
  tft.setFont(&fonts::FreeSansBold18pt7b);
  tft.drawString("EV WALLBOX", W / 2, 28);

  tft.setTextColor(TFT_WHITE);
  tft.setFont(&fonts::FreeSansBold12pt7b);
  tft.drawString("TFT TEST", W / 2, 82);
  tft.setTextColor(TFT_GREEN);
  tft.drawString("ESP32 ONLINE", W / 2, 112);

  // Colour bars.
  const uint32_t bars[] = {TFT_RED, TFT_GREEN, TFT_BLUE, TFT_YELLOW, TFT_CYAN, TFT_MAGENTA, TFT_WHITE, TFT_DARKGREY};
  const int bw = (W - 20) / 8;
  for (int i = 0; i < 8; i++) tft.fillRect(10 + i * bw, 132, bw - 4, 40, bars[i]);

  // Rectangles, lines, circles.
  const int y0 = 184;
  tft.drawRect(10, y0, W - 20, H - y0 - 34, TFT_WHITE);
  tft.drawRect(14, y0 + 4, W - 28, H - y0 - 42, 0x05FF);
  for (int i = 0; i <= 10; i++) {
    tft.drawLine(20, y0 + 10, 20 + i * (W - 40) / 10, H - 44, TFT_YELLOW);
  }
  tft.fillCircle(W - 70, y0 + (H - y0 - 34) / 2, 28, TFT_ORANGE);
  tft.drawCircle(W - 70, y0 + (H - y0 - 34) / 2, 34, TFT_WHITE);
  tft.fillRoundRect(W - 170, y0 + 14, 70, 36, 8, TFT_GREEN);

  // Candidate label (the user reports this number).
  tft.setFont(&fonts::FreeSans9pt7b);
  tft.setTextColor(TFT_WHITE);
  tft.setTextDatum(lgfx::bottom_left);
  char label[48];
  snprintf(label, sizeof(label), "#%d  %s  %dx%d", idx + 1, c.name, W, H);
  tft.drawString(label, 10, H - 6);
}

// Orientation check: "EV WALLBOX" top-left, arrow to the top-right corner.
static void drawOrientationScreen() {
  const int W = tft.width(), H = tft.height();
  tft.fillScreen(TFT_BLACK);
  tft.drawRect(0, 0, W, H, TFT_WHITE);

  tft.setTextColor(TFT_CYAN);
  tft.setFont(&fonts::FreeSansBold12pt7b);
  tft.setTextDatum(lgfx::top_left);
  tft.drawString("EV WALLBOX", 8, 8);

  // Arrow from the centre to the top-right corner.
  const int x0 = W / 2, y0 = H / 2 + 20, x1 = W - 10, y1 = 10;
  for (int d = -1; d <= 1; d++) tft.drawLine(x0 + d, y0, x1 + d, y1, TFT_YELLOW);
  tft.fillTriangle(x1, y1, x1 - 26, y1 + 4, x1 - 6, y1 + 24, TFT_YELLOW);

  tft.setTextColor(TFT_YELLOW);
  tft.setFont(&fonts::FreeSansBold9pt7b);
  tft.setTextDatum(lgfx::top_right);
  tft.drawString("TOP RIGHT", W - 40, 40);

  tft.setTextColor(TFT_WHITE);
  tft.setFont(&fonts::FreeSans9pt7b);
  tft.setTextDatum(lgfx::bottom_left);
  tft.drawString("bottom-left", 8, H - 8);
}

void setup() {
  Serial.begin(115200);
  delay(300);
  Serial.println("\n===== EV WALLBOX TFT TEST =====");
  // RD must idle HIGH (never request a read); the library doesn't drive it.
  if (!TFT_READBACK) {
    pinMode(pins::RD, OUTPUT);
    digitalWrite(pins::RD, HIGH);
  }
  configureBus();
}

void loop() {
#ifdef TFT_ONLY
  static const int order[] = {TFT_ONLY - 1};
#else
  static const int order[] = {7, 0, 1, 2, 3, 4, 5, 6};  // ILI9341 first (2.8" shield)
#endif
  for (int idx : order) {
    const Candidate& c = kCandidates[idx];
    configurePanel(c);
    tft.setPanel(c.panel);
    const bool ok = tft.init();
    Serial.printf("[tft] candidate #%d %s init=%s -> test screen\n", idx + 1, c.name, ok ? "ok" : "FAIL");
    tft.setRotation(1);
    if (TFT_READBACK) readbackTest();
    drawTestScreen(idx);
    delay(8000);
    drawOrientationScreen();
    delay(8000);
  }
}
