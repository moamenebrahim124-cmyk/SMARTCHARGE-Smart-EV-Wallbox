// TFT wiring diagnostic: per-pin drive test + pairwise short detection.
// Pins as wired: RST=32 CS=33 RS=15 WR=4 RD=2  D0..D7=21,13,26,25,17,16,27,14
//
// LCD_CS and LCD_RD are driven HIGH for the whole test so the 74HC245 data
// buffer stays in write direction (ESP32 -> LCD) and never drives back onto
// the ESP32 pins. They are only checked for "reads HIGH while driven HIGH"
// and as victims in the coupling test.
//
// The shield has a resistive touch panel on the bus lines: XP=D0, XM=RS,
// YP=CS, YM=D1 (measured: D0-RS 4.7k, CS-D1 639R). D0<->RS coupling and D1
// following CS (held HIGH) are therefore EXPECTED; any other coupling FAILS.
#include <Arduino.h>
#include <string.h>

struct P { const char* name; int gpio; };
static const P pins[] = {{"D0", 21}, {"D1", 13}, {"D2", 26}, {"D3", 25}, {"D4", 17}, {"D5", 16},
                         {"D6", 27}, {"D7", 14}, {"RST", 32}, {"RS", 15}, {"WR", 4}};
constexpr int N = sizeof(pins) / sizeof(pins[0]);
static const P held[] = {{"CS", 33}, {"RD", 2}};

static void holdHigh() {
  for (auto& h : held) {
    digitalWrite(h.gpio, HIGH);
    pinMode(h.gpio, OUTPUT);
    digitalWrite(h.gpio, HIGH);
  }
}
static bool expectedPair(const char* a, const char* b) {
  auto is = [](const char* x, const char* y, const char* u, const char* v) {
    return (!strcmp(x, u) && !strcmp(y, v)) || (!strcmp(x, v) && !strcmp(y, u));
  };
  return is(a, b, "D0", "RS") || is(a, b, "CS", "D1");
}
static void allInput() { for (auto& p : pins) pinMode(p.gpio, INPUT); }
static bool heldOk() {
  bool ok = true;
  for (auto& h : held) ok &= digitalRead(h.gpio) == HIGH;
  return ok;
}

void setup() {
  holdHigh();  // first thing: buffer direction ESP32 -> LCD
  Serial.begin(115200);
  delay(300);
  Serial.println("\n===== TFT WIRING DIAGNOSTIC (CS, RD held HIGH) =====");
  for (auto& h : held)
    Serial.printf("%-4s %4d | driven HIGH, reads %d | %s\n", h.name, h.gpio, digitalRead(h.gpio),
                  digitalRead(h.gpio) ? "OK (held HIGH)" : "FAIL: cannot hold HIGH");
  Serial.println("pin  gpio | pullup pulldn | drive0->pad drive1->pad | verdict");
  int bad = 0;
  for (int i = 0; i < N; i++) {
    allInput();
    const int g = pins[i].gpio;
    pinMode(g, INPUT_PULLUP);   delayMicroseconds(100); const int pu = digitalRead(g);
    pinMode(g, INPUT_PULLDOWN); delayMicroseconds(100); const int pd = digitalRead(g);
    pinMode(g, OUTPUT);
    digitalWrite(g, LOW);  delayMicroseconds(100); const int d0 = digitalRead(g);
    digitalWrite(g, HIGH); delayMicroseconds(100); const int d1 = digitalRead(g);
    pinMode(g, INPUT);
    const bool drives = d0 == 0 && d1 == 1;
    bad += !drives;
    const bool d1ViaCs = !strcmp(pins[i].name, "D1") && pu == 1 && pd == 1;  // YM tied to YP(CS, held HIGH)
    const char* rel = (pu == 1 && pd == 0) ? "follows pull (free)"
                    : d1ViaCs            ? "HIGH via touch panel CS-D1 (expected)"
                    : (pu == pd ? (pu ? "held HIGH" : "held LOW") : "?");
    if (!(pu == 1 && pd == 0) && !d1ViaCs) bad++;
    Serial.printf("%-4s %4d |   %d      %d   |     %d           %d     | low %s, high %s, released: %s\n",
                  pins[i].name, g, pu, pd, d0, d1, d0 == 0 ? "OK" : "FAIL", d1 == 1 ? "OK" : "FAIL", rel);
  }

  Serial.println("\nPairwise coupling test (driving one pin, others with weak opposite pulls):");
  int shorts = 0, expected = 0;
  for (int i = 0; i < N; i++) {
    for (int lvl = 0; lvl <= 1; lvl++) {
      allInput();
      for (int j = 0; j < N; j++) if (j != i) pinMode(pins[j].gpio, lvl ? INPUT_PULLDOWN : INPUT_PULLUP);
      pinMode(pins[i].gpio, OUTPUT);
      digitalWrite(pins[i].gpio, lvl);
      delayMicroseconds(200);
      for (int j = 0; j < N; j++) {
        if (j == i) continue;
        if (digitalRead(pins[j].gpio) != lvl) continue;
        // Following the driven level: confirm it actually tracks the driver.
        digitalWrite(pins[i].gpio, !lvl);
        delayMicroseconds(200);
        const int r2 = digitalRead(pins[j].gpio);
        digitalWrite(pins[i].gpio, lvl);
        if (r2 != lvl) {
          const bool exp = expectedPair(pins[i].name, pins[j].name);
          Serial.printf("  %s: %s(GPIO%d) drives %s(GPIO%d) at level %d\n",
                        exp ? "expected (touch panel)" : "COUPLING FAIL", pins[i].name, pins[i].gpio, pins[j].name,
                        pins[j].gpio, lvl);
          if (exp) expected++; else shorts++;
        }
      }
      if (!heldOk()) {
        Serial.printf("  COUPLING: driving %s(GPIO%d)=%d pulls a held line (CS/RD) LOW\n", pins[i].name,
                      pins[i].gpio, lvl);
        shorts++;
      }
    }
  }
  Serial.printf("  => %d unexpected coupling(s), %d expected touch-panel coupling(s)\n", shorts, expected);
  allInput();
  Serial.printf("RESULT: %s\n", (bad == 0 && shorts == 0 && heldOk()) ? "PASS" : "FAIL");
  Serial.println("===== END DIAGNOSTIC =====");
}

void loop() { delay(1000); }
