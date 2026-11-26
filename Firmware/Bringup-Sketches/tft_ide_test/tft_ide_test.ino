// EV Wallbox - TFT display test for the Arduino IDE (8-bit parallel shield).
//
// Board: "ESP32 Dev Module"   Port: COM7   Serial Monitor: 115200 baud
// Library: LovyanGFX (already installed in the IDE)
//
// Wiring (black ESP32 labels):
//   LCD_RST=32 LCD_CS=33 LCD_RS=15 LCD_WR=4 LCD_RD=2
//   LCD_D0=21 D1=13 D2=26 D3=25 D4=17 D5=16 D6=27 D7=14
//   Shield 5V = external 5V adapter, GND common with ESP32 GND.
//
// Pick the controller below (ILI9341 first for a 2.8" shield). If the screen
// stays white or shows garbage, change DRIVER and upload again.

#define DRIVER 1  // 1=ILI9341  2=ILI9486  3=ILI9488  4=ST7796  5=ILI9481  6=HX8357D

#include <LovyanGFX.hpp>

class LGFX : public lgfx::LGFX_Device {
#if DRIVER == 1
  lgfx::Panel_ILI9341 panel_;
  static constexpr int W = 240, H = 320;
  static constexpr const char* NAME = "ILI9341";
#elif DRIVER == 2
  lgfx::Panel_ILI9486 panel_;
  static constexpr int W = 320, H = 480;
  static constexpr const char* NAME = "ILI9486";
#elif DRIVER == 3
  lgfx::Panel_ILI9488 panel_;
  static constexpr int W = 320, H = 480;
  static constexpr const char* NAME = "ILI9488";
#elif DRIVER == 4
  lgfx::Panel_ST7796 panel_;
  static constexpr int W = 320, H = 480;
  static constexpr const char* NAME = "ST7796";
#elif DRIVER == 5
  lgfx::Panel_ILI9481 panel_;
  static constexpr int W = 320, H = 480;
  static constexpr const char* NAME = "ILI9481";
#else
  lgfx::Panel_HX8357D panel_;
  static constexpr int W = 320, H = 480;
  static constexpr const char* NAME = "HX8357D";
#endif
  lgfx::Bus_Parallel8 bus_;

 public:
  const char* name() const { return NAME; }
  LGFX() {
    auto b = bus_.config();
    b.i2s_port = I2S_NUM_0;
    b.freq_write = 10000000;  // 10 MHz: safe for jumper wires
    b.pin_wr = 4;
    b.pin_rd = 2;
    b.pin_rs = 15;
    b.pin_d0 = 21; b.pin_d1 = 13; b.pin_d2 = 26; b.pin_d3 = 25;
    b.pin_d4 = 17; b.pin_d5 = 16; b.pin_d6 = 27; b.pin_d7 = 14;
    bus_.config(b);
    panel_.setBus(&bus_);

    auto p = panel_.config();
    p.pin_cs = 33;
    p.pin_rst = 32;
    p.pin_busy = -1;
    p.panel_width = W;
    p.panel_height = H;
    p.memory_width = W;
    p.memory_height = H;
    p.readable = true;  // needed for readPixel()
    p.invert = false;
    p.rgb_order = false;
    p.dlen_16bit = false;
    p.bus_shared = false;
    panel_.config(p);
    setPanel(&panel_);
  }
};

LGFX tft;

// Fill the screen with known colours and read them back with readPixel().
void readbackTest() {
  struct { const char* name; uint16_t c; } cols[] = {
      {"RED", 0xF800}, {"GREEN", 0x07E0}, {"BLUE", 0x001F}, {"WHITE", 0xFFFF}, {"BLACK", 0x0000}};
  int pass = 0;
  for (auto& col : cols) {
    tft.fillScreen(col.c);
    delay(400);
    const uint16_t a = tft.readPixel(5, 5);
    const uint16_t b = tft.readPixel(tft.width() / 2, tft.height() / 2);
    const bool ok = a == col.c && b == col.c;
    pass += ok;
    Serial.printf("[readback] %-5s wrote %04X read %04X %04X -> %s\n", col.name, col.c, a, b, ok ? "PASS" : "FAIL");
  }
  Serial.printf("[readback] %d/5 colours PASS\n", pass);
}

void drawTestScreen() {
  const int W = tft.width(), H = tft.height();
  tft.fillScreen(TFT_BLACK);

  tft.fillRect(0, 0, W, 44, TFT_CYAN);
  tft.setTextDatum(middle_center);
  tft.setTextColor(TFT_BLACK);
  tft.setFont(&fonts::FreeSansBold12pt7b);
  tft.drawString("EV WALLBOX", W / 2, 22);

  tft.setTextColor(TFT_WHITE);
  tft.drawString("TFT TEST", W / 2, 66);
  tft.setTextColor(TFT_GREEN);
  tft.drawString("ESP32 ONLINE", W / 2, 94);

  const uint32_t bars[] = {TFT_RED, TFT_GREEN, TFT_BLUE, TFT_YELLOW, TFT_MAGENTA, TFT_WHITE};
  const int bw = (W - 20) / 6;
  for (int i = 0; i < 6; i++) tft.fillRect(10 + i * bw, 112, bw - 4, 30, bars[i]);

  tft.drawRect(10, 152, W - 20, H - 182, TFT_WHITE);
  for (int i = 0; i <= 8; i++) tft.drawLine(14, 156, 14 + i * (W - 28) / 8, H - 34, TFT_YELLOW);
  tft.fillCircle(W - 50, 190, 22, TFT_ORANGE);

  tft.setFont(&fonts::FreeSans9pt7b);
  tft.setTextColor(TFT_WHITE);
  tft.setTextDatum(bottom_left);
  tft.drawString(tft.name(), 10, H - 6);
}

void setup() {
  Serial.begin(115200);
  delay(300);
  Serial.printf("\n=== TFT TEST (Arduino IDE)  driver=%s ===\n", tft.name());
  const bool ok = tft.init();
  Serial.printf("init: %s\n", ok ? "ok" : "FAIL");
  tft.setRotation(1);  // landscape

  // Controller ID (MIPI 0xD3: expect xx 00 93 41 for ILI9341).
  tft.startWrite();
  const uint32_t id = tft.getPanel()->readCommand(0xD3, 0, 4);
  tft.endWrite();
  Serial.printf("ID reg 0xD3: %08lX\n", (unsigned long)id);

  readbackTest();
  drawTestScreen();
  Serial.println("Test screen drawn. Check the display.");
}

void loop() {
  delay(1000);
}
