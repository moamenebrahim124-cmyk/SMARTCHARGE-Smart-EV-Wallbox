// TFT bus probe — identifies the controller of an 8-bit parallel (8080) TFT
// by reading its ID registers over the RD line. No display library involved.
// Wiring under test (as built, do not change):
//   RST=32 CS=33 RS(DC)=15 WR=4 RD=2   D0..D7 = 21,13,26,25,17,16,27,14
#include <Arduino.h>

static const int RST = 32, CS = 33, RS = 15, WR = 4, RD = 2;
static const int D[8] = {21, 13, 26, 25, 17, 16, 27, 14};

static void busOut() { for (int p : D) pinMode(p, OUTPUT); }
static void busIn() { for (int p : D) pinMode(p, INPUT); }
static void put(uint8_t v) { for (int i = 0; i < 8; i++) digitalWrite(D[i], (v >> i) & 1); }
static uint8_t get() {
  uint8_t v = 0;
  for (int i = 0; i < 8; i++) v |= digitalRead(D[i]) << i;
  return v;
}
static void strobeWR() { digitalWrite(WR, LOW); delayMicroseconds(1); digitalWrite(WR, HIGH); }
static void cmd8(uint8_t c) { digitalWrite(RS, LOW); busOut(); put(c); strobeWR(); }
static void dat8(uint8_t d) { digitalWrite(RS, HIGH); busOut(); put(d); strobeWR(); }
static uint8_t rd8() {
  digitalWrite(RS, HIGH);
  busIn();
  digitalWrite(RD, LOW);
  delayMicroseconds(2);
  const uint8_t v = get();
  digitalWrite(RD, HIGH);
  delayMicroseconds(1);
  return v;
}

static void readReg(uint8_t reg, int n, const char* what) {
  digitalWrite(CS, LOW);
  cmd8(reg);
  uint8_t b[8];
  for (int i = 0; i < n; i++) b[i] = rd8();
  digitalWrite(CS, HIGH);
  busOut();
  Serial.printf("  reg 0x%02X (%-28s):", reg, what);
  for (int i = 0; i < n; i++) Serial.printf(" %02X", b[i]);
  Serial.println();
}

// ILI932x-style 16-bit register index 0x0000, 16-bit read.
static void readReg16Index0() {
  digitalWrite(CS, LOW);
  cmd8(0x00);
  cmd8(0x00);
  const uint8_t hi = rd8(), lo = rd8();
  digitalWrite(CS, HIGH);
  busOut();
  Serial.printf("  reg16 0x0000 (ILI932x driver code)   : %02X %02X\n", hi, lo);
}

static void window(uint16_t x0, uint16_t x1, uint16_t y) {
  cmd8(0x2A); dat8(x0 >> 8); dat8(x0); dat8(x1 >> 8); dat8(x1);  // CASET
  cmd8(0x2B); dat8(y >> 8); dat8(y); dat8(y >> 8); dat8(y);       // PASET
}

// Slow (bit-banged) frame-memory write -> read: RAMWR 0x2C / RAMRD 0x2E.
static void ramTest() {
  const uint16_t px[] = {0xF800, 0x07E0, 0x001F, 0xFFFF, 0x0000};
  const char* names[] = {"RED", "GREEN", "BLUE", "WHITE", "BLACK"};
  digitalWrite(CS, LOW);
  cmd8(0x3A); dat8(0x55);  // 16 bpp
  window(0, 4, 0);
  cmd8(0x2C);
  for (uint16_t p : px) { dat8(p >> 8); dat8(p & 0xFF); }
  digitalWrite(CS, HIGH);

  for (uint8_t rcmd : {0x2E, 0x3E}) {  // RAMRD, RAMRD-continue
    digitalWrite(CS, LOW);
    window(0, 4, 0);
    cmd8(rcmd);
    uint8_t b[16];
    for (int i = 0; i < 16; i++) b[i] = rd8();
    digitalWrite(CS, HIGH);
    busOut();
    Serial.printf("  RAM read cmd 0x%02X raw:", rcmd);
    for (uint8_t v : b) Serial.printf(" %02X", v);
    Serial.println();
    if (rcmd == 0x2E) {
      // ILI9341: 1 dummy byte, then R,G,B (6 bits each, left-aligned) per pixel.
      int pass = 0;
      for (int i = 0; i < 5; i++) {
        const uint8_t r = b[1 + i * 3], g = b[2 + i * 3], bl = b[3 + i * 3];
        const uint16_t c = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (bl >> 3);
        const bool ok = c == px[i];
        pass += ok;
        Serial.printf("  [ramrd] %-5s wrote %04X read %02X %02X %02X -> %04X %s\n", names[i], px[i], r, g, bl, c,
                      ok ? "PASS" : "FAIL");
      }
      Serial.printf("  [ramrd] %d/5 PASS\n", pass);
    }
  }
}

static void lineTest() {
  // With CS high the panel releases the bus: every line must follow the
  // ESP32's internal pull-up and pull-down. A line that doesn't is shorted,
  // stuck, or driven by something else.
  digitalWrite(CS, HIGH);
  Serial.println("Data-line test (CS high, panel released):");
  bool ok = true;
  for (int i = 0; i < 8; i++) {
    pinMode(D[i], INPUT_PULLUP);
    delayMicroseconds(50);
    const int up = digitalRead(D[i]);
    pinMode(D[i], INPUT_PULLDOWN);
    delayMicroseconds(50);
    const int dn = digitalRead(D[i]);
    const bool good = up == 1 && dn == 0;
    ok &= good;
    Serial.printf("  D%d (GPIO%-2d): pull-up->%d pull-down->%d  %s\n", i, D[i], up, dn,
                  good ? "free" : (up == dn ? (up ? "STUCK HIGH (external pull-up?)" : "STUCK LOW") : "?"));
    pinMode(D[i], INPUT);
  }
  Serial.printf("  => %s\n", ok ? "all 8 data lines free" : "CHECK FLAGGED LINES");
}

void setup() {
  Serial.begin(115200);
  delay(300);
  Serial.println("\n===== TFT BUS PROBE (8-bit parallel) =====");
  for (int p : {RST, CS, RS, WR, RD}) {
    pinMode(p, OUTPUT);
    digitalWrite(p, HIGH);
  }
  lineTest();
  busOut();
  // Hardware reset.
  digitalWrite(RST, HIGH); delay(5);
  digitalWrite(RST, LOW);  delay(20);
  digitalWrite(RST, HIGH); delay(150);

  for (int pass = 0; pass < 2; pass++) {
    Serial.printf("ID registers (pass %d):\n", pass + 1);
    readReg(0x04, 4, "RDDID: dummy,MID,ID2,ID3");
    readReg(0xD3, 4, "RDID4: dummy,00,93/94/77,xx");
    readReg(0xBF, 6, "ILI9481 device code");
    readReg(0xDA, 2, "RDID1");
    readReg(0xDB, 2, "RDID2");
    readReg(0xDC, 2, "RDID3");
    readReg(0x0A, 2, "power mode");
    readReg(0x0C, 2, "pixel format");
    readReg16Index0();
    delay(200);
  }
  // Functional read/write test with MIPI-DCS commands every candidate
  // controller (ILI9341/9481/9486/9488, ST7796, HX8357) implements.
  Serial.println("Write -> read-back test:");
  readReg(0x0A, 2, "power mode (after reset)");
  digitalWrite(CS, LOW); cmd8(0x11); digitalWrite(CS, HIGH);  // sleep out
  delay(150);
  readReg(0x0A, 2, "power mode (after SLPOUT)");
  digitalWrite(CS, LOW); cmd8(0x29); digitalWrite(CS, HIGH);  // display on
  delay(20);
  readReg(0x0A, 2, "power mode (after DISPON)");
  const uint8_t fmts[] = {0x66, 0x55, 0x66};
  for (uint8_t f : fmts) {
    digitalWrite(CS, LOW); cmd8(0x3A); dat8(f); digitalWrite(CS, HIGH);
    char what[32];
    snprintf(what, sizeof(what), "pixel fmt after COLMOD=0x%02X", f);
    readReg(0x0C, 2, what);
  }
  digitalWrite(CS, LOW); cmd8(0x36); dat8(0x48); digitalWrite(CS, HIGH);
  readReg(0x0B, 2, "MADCTL after write 0x48");
  digitalWrite(CS, LOW); cmd8(0x36); dat8(0x28); digitalWrite(CS, HIGH);
  readReg(0x0B, 2, "MADCTL after write 0x28");
  readReg(0xD3, 6, "RDID4 (after wake)");
  readReg(0x04, 6, "RDDID (after wake)");
  ramTest();
  Serial.println("===== END PROBE =====");
}

void loop() { delay(1000); }
