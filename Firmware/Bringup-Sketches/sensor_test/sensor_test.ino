// Standalone sensor bring-up / calibration sketch: 2x SCT-013 + ZMPT101B on ADC1.
//
// Wiring (user-verified):
//   GPIO34  box current   SCT-013-100 (100 A / 1 V rms, internal burden), box incoming phase
//   GPIO35  voltage       ZMPT101B (VCC 5 V) -> divider 10k / 20k
//   GPIO36  house current SCT-013-100 (100 A / 1 V rms), optional
//   Each CT: 3V3 -10k- M -10k- GND, 10 uF M->GND; black -> M, red -> GPIO.
//
// Only reads the three ADC pins. The relay pin (GPIO12) is held LOW (OFF) the
// same way hal/RelayController.h does it; no other GPIO is touched.
//
// Once per second: one 200 ms window (10 cycles at 50 Hz), channels sampled
// interleaved at 4 kHz each with analogReadMilliVolts (eFuse calibration).
// Single-sample ADC spikes are removed with a 5-point median. The midpoint is
// the measured window mean, never a constant.
//
// Serial commands (end with Enter):
//   CAL V <v> | CAL I1 <a> | CAL I2 <a>   set factor (V or A per 1 V rms at the pin), saved in NVS
//   CAL ?                                 show factors
//   E0                                    reset energy
//   raw                                   toggle per-channel raw stats
//   solo <0|1|2> | all                    sample one channel only / all (crosstalk check)
//   dump                                  next window as CSV (mV, despiked)
//   burst <0|1|2>                         2000 back-to-back raw reads of one channel
//   WIFI OFF | WIFI AP | WIFI STA         radio for the noise investigation (STA = stored credentials)
//   WIFI SLEEP ON|OFF | WIFI TX <dBm>     modem sleep / TX power (2..20 dBm)
//   PING                                  STA: send traffic during windows (TCP to gateway)

#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include <math.h>

constexpr int kRelayPin = 12;

enum { CH_I1 = 0, CH_V = 1, CH_I2 = 2, kNumCh = 3 };
static const char* const kName[kNumCh] = {"I_car  GPIO34", "V      GPIO35", "I_house GPIO36"};
static const int kPin[kNumCh] = {34, 35, 36};

constexpr uint32_t kPeriodUs = 250;   // 4 kHz per channel
constexpr uint32_t kSamples = 800;    // 200 ms = 10 cycles at 50 Hz
static uint16_t raw[kNumCh][kSamples];
static float sig[kNumCh][kSamples];   // despiked, DC removed, in V at the pin

// Fault thresholds (on despiked mV at the pin).
constexpr float kClipLowMv = 150, kClipHighMv = 3100;   // 142 mV = ADC floor at 11 dB
constexpr float kMidLowMv = 1400, kMidHighMv = 1950;
constexpr float kFlatP2pMv = 3;
constexpr float kPersistA = 0.3f;         // current counts as non-zero only above this ...
constexpr int kPersistWindows = 3;        // ... for this many consecutive windows
constexpr float kGridPresentV = 150.0f;

// Calibration: V (or A) per 1 V rms at the ESP32 pin. 0 = not calibrated.
static float calV = 0, calI1 = 100.0f, calI2 = 100.0f;  // CT factors start at the nominal rating
static bool calVSet = false, calI1Set = false, calI2Set = false;
static Preferences prefs;

static bool pingTraffic = false;
static int solo = -1;
static bool showRaw = true, dumpNext = false;
static double energyWh = 0;
static uint32_t lastWindowMs = 0;

#include "sensor_types.h"

// Background radio traffic (core 0): UDP packets to the gateway's discard
// port every 5 ms while PING is on, so TX bursts overlap the ADC windows.
#include <WiFiUdp.h>
static void trafficTask(void*) {
  WiFiUDP udp;
  static uint8_t payload[512];
  for (;;) {
    if (pingTraffic && WiFi.status() == WL_CONNECTED) {
      udp.beginPacket(WiFi.gatewayIP(), 9);
      udp.write(payload, sizeof(payload));
      udp.endPacket();
    }
    vTaskDelay(pdMS_TO_TICKS(5));
  }
}

// NVS namespace "sensorcal" (shared with the wallbox firmware):
//   v / i1 / i2              factor (V or A per 1 V rms at the pin)
//   v_src / i1_src / i2_src  "reference" (set from a reference reading) or
//                            "nominal" (rated value, uncalibrated)
static void loadCal() {
  prefs.begin("sensorcal", false);
  calVSet = prefs.isKey("v");  if (calVSet) calV = prefs.getFloat("v");
  calI1Set = prefs.isKey("i1"); if (calI1Set) calI1 = prefs.getFloat("i1");
  calI2Set = prefs.isKey("i2"); if (calI2Set) calI2 = prefs.getFloat("i2");
  if (!calI1Set && !prefs.isKey("i1_src")) prefs.putString("i1_src", "nominal");
  if (!calI2Set && !prefs.isKey("i2_src")) prefs.putString("i2_src", "nominal");
  prefs.end();
}

static void printCal() {
  prefs.begin("sensorcal", true);
  const String vs = prefs.getString("v_src", "none"), i1s = prefs.getString("i1_src", "none"),
               i2s = prefs.getString("i2_src", "none");
  prefs.end();
  Serial.printf("[cal] V=%.2f V/V (%s)  I1=%.3f A/V (%s%s)  I2=%.3f A/V (%s%s)\n", calV,
                calVSet ? vs.c_str() : "NOT CALIBRATED", calI1, i1s.c_str(), i1s == "nominal" ? ", uncalibrated" : "",
                calI2, i2s.c_str(), i2s == "nominal" ? ", uncalibrated" : "");
}

static void handleLine(String line) {
  line.trim();
  String up = line; up.toUpperCase();
  if (up.startsWith("CAL ")) {
    String rest = up.substring(4); rest.trim();
    if (rest == "?") { printCal(); return; }
    const int sp = rest.indexOf(' ');
    const String key = sp > 0 ? rest.substring(0, sp) : rest;
    const float val = sp > 0 ? rest.substring(sp + 1).toFloat() : 0;
    if (!(val > 0 && val < 100000)) { Serial.println("[cal] ERROR: value must be > 0"); return; }
    prefs.begin("sensorcal", false);
    if (key == "V") { calV = val; calVSet = true; prefs.putFloat("v", val); prefs.putString("v_src", "reference"); }
    else if (key == "I1") { calI1 = val; calI1Set = true; prefs.putFloat("i1", val); prefs.putString("i1_src", "reference"); }
    else if (key == "I2") { calI2 = val; calI2Set = true; prefs.putFloat("i2", val); prefs.putString("i2_src", "reference"); }
    else { prefs.end(); Serial.println("[cal] ERROR: use CAL V|I1|I2 <value>"); return; }
    prefs.end();
    printCal();
  } else if (up == "WIFI OFF") {
    WiFi.disconnect(true);
    WiFi.mode(WIFI_OFF);
    Serial.println("[wifi] off");
  } else if (up == "WIFI AP") {
    WiFi.mode(WIFI_AP);
    WiFi.softAP("sensor-test-noise", "noise-test-123");
    Serial.println("[wifi] AP sensor-test-noise");
  } else if (up == "WIFI STA") {
    WiFi.mode(WIFI_STA);
    WiFi.begin();  // credentials stored in NVS by the wallbox firmware
    const uint32_t t0 = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - t0 < 15000) delay(100);
    Serial.printf("[wifi] STA %s ip=%s rssi=%d\n", WiFi.status() == WL_CONNECTED ? "connected" : "NOT connected",
                  WiFi.localIP().toString().c_str(), WiFi.RSSI());
  } else if (up == "WIFI SLEEP ON" || up == "WIFI SLEEP OFF") {
    WiFi.setSleep(up == "WIFI SLEEP ON");
    Serial.printf("[wifi] sleep %s\n", up == "WIFI SLEEP ON" ? "on" : "off");
  } else if (up.startsWith("WIFI TX ")) {
    const int dbm = up.substring(8).toInt();
    const wifi_power_t p = dbm <= 2 ? WIFI_POWER_2dBm : dbm <= 5 ? WIFI_POWER_5dBm : dbm <= 8 ? WIFI_POWER_8_5dBm
                           : dbm <= 11 ? WIFI_POWER_11dBm : dbm <= 15 ? WIFI_POWER_15dBm : dbm <= 17 ? WIFI_POWER_17dBm
                           : WIFI_POWER_19_5dBm;
    WiFi.setTxPower(p);
    Serial.printf("[wifi] tx power set (%d quarter-dBm)\n", (int)WiFi.getTxPower());
  } else if (up == "PING") {
    pingTraffic = !pingTraffic;
    Serial.printf("[wifi] traffic %s\n", pingTraffic ? "on" : "off");
  } else if (up == "E0") { energyWh = 0; Serial.println("[energy] reset"); }
  else if (up == "RAW") { showRaw = !showRaw; }
  else if (up == "ALL") { solo = -1; Serial.println("[mode] all channels"); }
  else if (up.startsWith("SOLO ")) {
    const int c = up.substring(5).toInt();
    if (c >= 0 && c < kNumCh) { solo = c; Serial.printf("[mode] solo %s\n", kName[c]); }
  } else if (up == "DUMP") dumpNext = true;
  else if (up.startsWith("BURST ")) {
    const int c = up.substring(6).toInt();
    if (c < 0 || c >= kNumCh) return;
    static uint16_t b[2000];
    const uint32_t t0 = micros();
    for (int k = 0; k < 2000; k++) b[k] = analogReadMilliVolts(kPin[c]);
    const uint32_t dt = micros() - t0;
    Serial.printf("BURST_BEGIN %s fs=%.1f\n", kName[c], 2000 * 1e6f / dt);
    for (int k = 0; k < 2000; k++) Serial.printf("%u\n", b[k]);
    Serial.println("BURST_END");
  } else if (line.length()) Serial.println("[?] commands: CAL V|I1|I2 <x>, CAL ?, E0, raw, solo <n>, all, dump, burst <n>");
}

static void pollSerial() {
  static String line;
  while (Serial.available()) {
    const char ch = Serial.read();
    if (ch == '\n' || ch == '\r') { if (line.length()) handleLine(line); line = ""; }
    else if (line.length() < 64) line += ch;
  }
}

// Median of 5 (insertion sort). Removes the 1-3 sample ADC spikes seen on the
// bench; distorts a clean 50 Hz sine at 4 kHz by < 0.05 % RMS.
static inline float med3(float a, float b, float c) { return max(min(a, b), min(max(a, b), c)); }

static inline float med5(float a, float b, float c, float d, float e) {
  float v[5] = {a, b, c, d, e};
  for (int i = 1; i < 5; i++)
    for (int j = i; j > 0 && v[j - 1] > v[j]; j--) { const float t = v[j]; v[j] = v[j - 1]; v[j - 1] = t; }
  return v[2];
}

// Despike (5-point median), stats on mV, then DC-removed signal in V.
static ChStats process(int c) {
  ChStats s{1e9f, -1e9f, 0, 0, ST_OK};
  float* x = sig[c];
  for (uint32_t k = 0; k < kSamples; k++) {
    auto r = [&](int j) { return (float)raw[c][j < 0 ? 0 : (j >= (int)kSamples ? kSamples - 1 : j)]; };
    x[k] = med5(r(k - 2), r(k - 1), r(k), r(k + 1), r(k + 2));
  }
  double sum = 0;
  for (uint32_t k = 0; k < kSamples; k++) { s.mn = min(s.mn, x[k]); s.mx = max(s.mx, x[k]); sum += x[k]; }
  s.mean = sum / kSamples;
  double s2 = 0;
  for (uint32_t k = 0; k < kSamples; k++) { x[k] = (x[k] - s.mean) / 1000.0f; s2 += (double)x[k] * x[k]; }
  s.rmsMv = sqrt(s2 / kSamples) * 1000.0f;
  if (s.mx - s.mn < kFlatP2pMv) s.st = ST_FLAT;
  else if (s.mean < kMidLowMv || s.mean > kMidHighMv) s.st = ST_MID;
  else if (s.mn <= kClipLowMv || s.mx >= kClipHighMv) s.st = ST_CLIP;
  return s;
}

// Frequency from rising zero crossings (hysteresis, linear interpolation).
static float frequency(const float* v, float vrmsPin, float fs) {
  // Hysteresis 30 % of the peak; crossings closer than 12 ms (> 83 Hz) are
  // rejected as noise.
  const float hyst = max(0.01f, vrmsPin * 1.414f * 0.3f);
  const float minGap = fs * 0.012f;
  bool armed = false;
  double first = -1, last = -1;
  int n = 0;
  for (uint32_t k = 1; k < kSamples; k++) {
    const float a = v[k - 1], b = v[k];
    if (a < -hyst) armed = true;
    if (armed && a < 0 && b >= 0) {
      const double t = (k - 1) + a / (a - b);
      if (last >= 0 && t - last < minGap) { armed = false; continue; }
      if (first < 0) first = t;
      last = t; n++; armed = false;
    }
  }
  return (n >= 3 && last > first) ? (n - 1) * fs / (last - first) : NAN;
}

void setup() {
  digitalWrite(kRelayPin, LOW);  // relay OFF before the pin becomes an output
  pinMode(kRelayPin, OUTPUT);
  digitalWrite(kRelayPin, LOW);

  Serial.begin(115200);
  delay(300);
  analogReadResolution(12);
  for (int c = 0; c < kNumCh; c++) analogSetPinAttenuation(kPin[c], ADC_11db);
  for (int c = 0; c < kNumCh; c++) analogReadMilliVolts(kPin[c]);  // warm-up
  loadCal();
  WiFi.mode(WIFI_OFF);  // radio off by default (noise baseline)
  xTaskCreatePinnedToCore(trafficTask, "traffic", 4096, nullptr, 1, nullptr, 0);

  Serial.println();
  Serial.println("=== sensor_test: SCT-013-100 (GPIO34), ZMPT101B (GPIO35), SCT-013-100 (GPIO36) ===");
  Serial.println("ADC1 11 dB, analogReadMilliVolts, 200 ms window, median-5 despike, relay GPIO12 held LOW (OFF)");
  printCal();
}

void loop() {
  static uint32_t lastMs = 0;
  static uint32_t window = 0;
  pollSerial();
  if (millis() - lastMs < 1000) return;
  lastMs = millis();

  const uint32_t t0 = micros();
  uint32_t next = t0, maxGap = 0, prev = t0;
  for (uint32_t k = 0; k < kSamples; k++) {
    while ((int32_t)(micros() - next) < 0) {}
    const uint32_t t = micros();
    if (k) maxGap = max(maxGap, t - prev);
    prev = t;
    for (int c = 0; c < kNumCh; c++) raw[c][k] = (solo < 0 || solo == c) ? analogReadMilliVolts(kPin[c]) : 0;
    next += kPeriodUs;
  }
  const float fs = kSamples * 1e6f / (micros() - t0);
  const uint32_t nowMs = millis();
  const uint32_t dtMs = lastWindowMs ? nowMs - lastWindowMs : 0;
  lastWindowMs = nowMs;

  ChStats st[kNumCh];
  for (int c = 0; c < kNumCh; c++) st[c] = process(c);

  Serial.printf("\n#%lu t=%lus fs=%.0fHz/ch maxGap=%luus\n", (unsigned long)++window, (unsigned long)(nowMs / 1000), fs,
                (unsigned long)maxGap);
  if (dumpNext) {
    dumpNext = false;
    Serial.printf("DUMP_BEGIN fs=%.1f\n", fs);
    for (uint32_t k = 0; k < kSamples; k++) Serial.printf("%u,%u,%u\n", raw[0][k], raw[1][k], raw[2][k]);
    Serial.println("DUMP_END");
  }
  if (showRaw || solo >= 0)
    for (int c = 0; c < kNumCh; c++) {
      if (solo >= 0 && solo != c) continue;
      Serial.printf("  %-15s min %6.0f max %6.0f mean %7.1f mV | acRMS %7.2f mV | %s\n", kName[c], st[c].mn, st[c].mx,
                    st[c].mean, st[c].rmsMv, statusName(st[c].st));
    }
  if (solo >= 0) return;

  // ---- Physical quantities (UNAVAILABLE on any sensor fault; never fabricated) ----
  const bool vOk = st[CH_V].ok() && calV > 0;
  const bool i1Ok = st[CH_I1].ok(), i2Ok = st[CH_I2].ok();
  const float vrms = st[CH_V].rmsMv / 1000.0f * calV;
  const float hz = st[CH_V].ok() ? frequency(sig[CH_V], st[CH_V].rmsMv / 1000.0f, fs) : NAN;

  auto rawCurrent = [&](int c, float k, float& irms, float& p) {
    irms = st[c].rmsMv / 1000.0f * k;
    double svi = 0;
    for (uint32_t n = 0; n < kSamples; n++) svi += (double)sig[CH_V][n] * sig[c][n];
    p = svi / kSamples * calV * k;
  };

  char line[200];
  int len = 0;
  if (!st[CH_V].ok()) len += snprintf(line + len, sizeof(line) - len, "  V: UNAVAILABLE (%s)", statusName(st[CH_V].st));
  else if (calV <= 0) len += snprintf(line + len, sizeof(line) - len, "  V: NOT CALIBRATED (%.2f mV rms at pin)", st[CH_V].rmsMv);
  else len += snprintf(line + len, sizeof(line) - len, "  V: %.1f V%s", vrms, vrms < kGridPresentV ? " (NO GRID)" : "");
  if (isnan(hz)) len += snprintf(line + len, sizeof(line) - len, "  f: --");
  else len += snprintf(line + len, sizeof(line) - len, "  f: %.2f Hz", hz);
  Serial.println(line);

  // Reported I and P = median of the last 3 windows (rejects isolated EMI
  // bursts), then a persistence rule: non-zero only while that median has
  // been > kPersistA for kPersistWindows consecutive windows; otherwise 0 A.
  // Energy accumulates only while the rule holds.
  static float histI[2][3], histP[2][3];
  static int histN[2] = {0, 0};
  static int above[2] = {0, 0};
  const int chs[2] = {CH_I1, CH_I2};
  const float ks[2] = {calI1, calI2};
  const char* labels[2] = {"car  ", "house"};
  for (int j = 0; j < 2; j++) {
    const int c = chs[j];
    if (!st[c].ok()) {
      histN[j] = 0;
      above[j] = 0;
      Serial.printf("  I_%s: UNAVAILABLE (%s)\n", labels[j], statusName(st[c].st));
      continue;
    }
    float wi, wp;
    rawCurrent(c, ks[j], wi, wp);
    for (int h = 2; h > 0; h--) { histI[j][h] = histI[j][h - 1]; histP[j][h] = histP[j][h - 1]; }
    histI[j][0] = wi; histP[j][0] = wp;
    if (histN[j] < 3) histN[j]++;
    float irms = histN[j] < 3 ? wi : med3(histI[j][0], histI[j][1], histI[j][2]);
    float p = histN[j] < 3 ? wp : med3(histP[j][0], histP[j][1], histP[j][2]);
    above[j] = irms > kPersistA ? above[j] + 1 : 0;
    if (above[j] < kPersistWindows) { irms = 0; p = 0; }
    if (!vOk) { Serial.printf("  I_%s: %.3f A (win %.3f)   P/S/PF: -- (voltage unavailable)\n", labels[j], irms, wi); continue; }
    const float sva = vrms * irms;
    const float pf = sva > 1.0f ? min(1.0f, fabsf(p) / sva) : NAN;
    if (c == CH_I1 && p > 0 && dtMs) energyWh += p * dtMs / 3600000.0;
    char pfs[12] = "--";
    if (!isnan(pf)) snprintf(pfs, sizeof(pfs), "%.3f", pf);
    Serial.printf("  I_%s: %.3f A (win %.3f)   P=%.1f W  S=%.1f VA  PF=%s\n", labels[j], irms, wi, p, sva, pfs);
  }
  Serial.printf("  E_car: %.4f kWh%s\n", energyWh / 1000.0, (vOk && i1Ok) ? "" : " (not integrating: sensor unavailable)");
  (void)i2Ok;
}
