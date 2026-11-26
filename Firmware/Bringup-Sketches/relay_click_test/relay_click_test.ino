// ONE-TIME relay + contactor click test (user-approved 2026-10-20).
//
// Contactor outputs (terminals 2 and 4) are NOT connected: no load. The box
// has no coil fuse and no earth wire yet, so this sketch is deliberately minimal:
//   - GPIO12 LOW at boot, nothing happens until "CLICK TEST START" is typed
//   - 3 cycles: ON 2 s, OFF 3 s, serial countdown before each cycle
//   - hard limit: an esp_timer forces GPIO12 LOW 2.9 s after every ON,
//     independent of the loop (GPIO12 never HIGH longer than 3 s)
//   - abort (GPIO12 LOW at once, latched, no further cycles) on:
//       box current > 1 A, any sensor fault (V or I status), V outside 207-253 V,
//       or any key typed during the test
//   - afterwards GPIO12 stays LOW until reset; the test cannot be repeated
//     without re-flashing
// Measurement: same method as sensor_test (ADC1 11 dB, analogReadMilliVolts,
// 200 ms windows, 5-point median despike, dynamic midpoint), calibration from
// NVS "sensorcal" (V reference; GPIO34 SCT-013-100 nominal 100 A/V if unset).
//
// Pins: relay GPIO12 (via BC547), V GPIO35, box current GPIO34. Nothing else.

#include <Arduino.h>
#include <Preferences.h>
#include <driver/gpio.h>
#include <esp_timer.h>
#include <math.h>

#include "click_types.h"

constexpr int kRelayPin = 12;
constexpr int kVPin = 35, kIPin = 34;
constexpr uint32_t kOnMs = 2000, kOffMs = 3000, kHardLimitMs = 2900;
constexpr int kCycles = 3;
constexpr float kMaxA = 1.0f, kMinV = 207.0f, kMaxV = 253.0f;
constexpr uint32_t kN = 800, kPeriodUs = 250;

static uint16_t rawV[kN], rawI[kN];
static float calV = 0, calI = 100.0f;
static bool done = false;
static esp_timer_handle_t guard;

static void relayLow() { gpio_set_level((gpio_num_t)kRelayPin, 0); }
static void guardCb(void*) { relayLow(); }  // hard limit, runs in the esp_timer task


static float med5(const uint16_t* b, int k) {
  float v[5];
  for (int j = 0; j < 5; j++) { int i = k + j - 2; i = i < 0 ? 0 : (i >= (int)kN ? kN - 1 : i); v[j] = b[i]; }
  for (int i = 1; i < 5; i++)
    for (int j = i; j > 0 && v[j - 1] > v[j]; j--) { const float t = v[j]; v[j] = v[j - 1]; v[j - 1] = t; }
  return v[2];
}

// mV stats + AC RMS (V at the pin); status as in sensor_test.
static bool chan(const uint16_t* b, float& rmsPinV, const char* name, char* why, size_t whyLen) {
  static float x[kN];
  float mn = 1e9f, mx = -1e9f; double sum = 0;
  for (uint32_t k = 0; k < kN; k++) { x[k] = med5(b, k); mn = min(mn, x[k]); mx = max(mx, x[k]); sum += x[k]; }
  const float mean = sum / kN;
  double s2 = 0;
  for (uint32_t k = 0; k < kN; k++) { const double d = x[k] - mean; s2 += d * d; }
  rmsPinV = sqrt(s2 / kN) / 1000.0f;
  const char* st = nullptr;
  if (mx - mn < 3) st = "FLAT_SIGNAL";
  else if (mean < 1400 || mean > 1950) st = "MIDPOINT_OUT_OF_RANGE";
  else if (mn <= 150 || mx >= 3100) st = "CLIPPING";
  if (st) snprintf(why, whyLen, "%s %s", name, st);
  return !st;
}

static Win window() {
  const uint32_t t0 = micros();
  uint32_t next = t0;
  for (uint32_t k = 0; k < kN; k++) {
    while ((int32_t)(micros() - next) < 0) {}
    rawV[k] = analogReadMilliVolts(kVPin);
    rawI[k] = analogReadMilliVolts(kIPin);
    next += kPeriodUs;
  }
  Win w{};
  float pv, pi;
  w.vOk = chan(rawV, pv, "V", w.why, sizeof(w.why));
  w.iOk = chan(rawI, pi, "I", w.vOk ? w.why : w.why + strlen(w.why), w.vOk ? sizeof(w.why) : sizeof(w.why) - strlen(w.why));
  w.vrms = pv * calV;
  w.irms = pi * calI;
  return w;
}

// Abort reason for a window, or nullptr if safe.
static const char* unsafe(const Win& w, char* buf, size_t n) {
  if (!w.vOk || !w.iOk) { snprintf(buf, n, "sensor fault: %s", w.why); return buf; }
  if (w.irms > kMaxA) { snprintf(buf, n, "current %.2f A > %.1f A", w.irms, kMaxA); return buf; }
  if (w.vrms < kMinV || w.vrms > kMaxV) { snprintf(buf, n, "voltage %.1f V outside %.0f-%.0f V", w.vrms, kMinV, kMaxV); return buf; }
  return nullptr;
}

static bool userAbort() {
  bool any = false;
  while (Serial.available()) { Serial.read(); any = true; }
  return any;
}

static void abortTest(const char* why) {
  relayLow();
  esp_timer_stop(guard);
  Serial.printf("\n[click] *** ABORT: %s -> GPIO12 LOW (latched). Test over. ***\n", why);
  done = true;
}

static void runTest() {
  char buf[96];
  Serial.println("[click] pre-check (3 windows, relay OFF) ...");
  for (int i = 0; i < 3; i++) {
    const Win w = window();
    Serial.printf("[click]   pre  V=%.1f V  I=%.3f A  %s\n", w.vrms, w.irms, w.vOk && w.iOk ? "OK" : w.why);
    if (const char* r = unsafe(w, buf, sizeof(buf))) { abortTest(r); return; }
  }
  for (int c = 1; c <= kCycles; c++) {
    for (int s = 3; s >= 1; s--) {
      Serial.printf("[click] cycle %d/%d: relay ON in %d ...\n", c, kCycles, s);
      delay(1000);
      if (userAbort()) { abortTest("key pressed"); return; }
    }
    const Win pre = window();
    if (const char* r = unsafe(pre, buf, sizeof(buf))) { abortTest(r); return; }

    gpio_set_level((gpio_num_t)kRelayPin, 1);
    const uint32_t onAt = millis();
    esp_timer_start_once(guard, kHardLimitMs * 1000ULL);
    Serial.printf("[click] cycle %d: GPIO12=HIGH (relay ON)  t=%lu ms\n", c, (unsigned long)onAt);
    float vmin = 1e9f, vmax = 0, imax = 0;
    int n = 0;
    while (millis() - onAt < kOnMs - 200) {  // windows are 200 ms: stop sampling in time
      const Win w = window();
      n++;
      vmin = min(vmin, w.vrms); vmax = max(vmax, w.vrms); imax = max(imax, w.irms);
      Serial.printf("[click]   ON   t=%4lu ms  GPIO12=%d  V=%.1f V  I=%.3f A\n", (unsigned long)(millis() - onAt),
                    gpio_get_level((gpio_num_t)kRelayPin), w.vrms, w.irms);
      if (const char* r = unsafe(w, buf, sizeof(buf))) { abortTest(r); return; }
      if (userAbort()) { abortTest("key pressed"); return; }
    }
    while (millis() - onAt < kOnMs) {}
    relayLow();
    esp_timer_stop(guard);
    const uint32_t onFor = millis() - onAt;
    Serial.printf("[click] cycle %d: GPIO12=LOW (relay OFF) after %lu ms | ON summary: V %.1f-%.1f V, I max %.3f A (%d windows)\n",
                  c, (unsigned long)onFor, vmin, vmax, imax, n);
    const uint32_t offAt = millis();
    while (millis() - offAt < kOffMs) {
      const Win w = window();
      Serial.printf("[click]   OFF  t=%4lu ms  GPIO12=%d  V=%.1f V  I=%.3f A\n", (unsigned long)(millis() - offAt),
                    gpio_get_level((gpio_num_t)kRelayPin), w.vrms, w.irms);
      if (userAbort()) { abortTest("key pressed"); return; }
    }
  }
  relayLow();
  Serial.println("\n[click] DONE: 3 cycles completed. GPIO12 LOW permanently (reset or re-flash to leave).");
  done = true;
}

void setup() {
  digitalWrite(kRelayPin, LOW);  // define LOW before enabling the driver (strapping pin)
  pinMode(kRelayPin, OUTPUT);
  digitalWrite(kRelayPin, LOW);
  Serial.begin(115200);
  delay(300);
  analogReadResolution(12);
  analogSetPinAttenuation(kVPin, ADC_11db);
  analogSetPinAttenuation(kIPin, ADC_11db);
  analogReadMilliVolts(kVPin);
  analogReadMilliVolts(kIPin);
  Preferences p;
  p.begin("sensorcal", true);
  calV = p.getFloat("v", 0);
  calI = p.getFloat("i1", 100.0f);
  p.end();
  const esp_timer_create_args_t a = {.callback = guardCb, .arg = nullptr, .dispatch_method = ESP_TIMER_TASK,
                                     .name = "relay_guard", .skip_unhandled_events = true};
  esp_timer_create(&a, &guard);

  Serial.println();
  Serial.println("=== relay_click_test: ONE user-approved click test, contactor outputs unconnected ===");
  Serial.printf("GPIO12=%d (LOW). cal V=%.2f V/V, I(GPIO34)=%.1f A/V. Limits: I<=%.1f A, V %.0f-%.0f V, ON %lu ms (hard %lu ms)\n",
                gpio_get_level((gpio_num_t)kRelayPin), calV, calI, kMaxA, kMinV, kMaxV, (unsigned long)kOnMs,
                (unsigned long)kHardLimitMs);
  if (!(calV > 0)) {
    Serial.println("[click] voltage not calibrated in NVS -> test refused.");
    done = true;
    return;
  }
  Serial.println("Type CLICK TEST START + Enter to begin. Any key during the test aborts.");
}

void loop() {
  static String line;
  if (done) { relayLow(); delay(100); return; }
  while (Serial.available()) {
    const char ch = Serial.read();
    if (ch == '\n' || ch == '\r') {
      line.trim();
      if (line == "CLICK TEST START") runTest();
      else if (line.length()) Serial.println("[click] waiting for: CLICK TEST START");
      line = "";
    } else if (line.length() < 32) {
      line += ch;
    }
  }
}
