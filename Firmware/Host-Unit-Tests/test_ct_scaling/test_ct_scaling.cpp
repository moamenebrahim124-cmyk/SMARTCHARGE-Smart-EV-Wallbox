// Host test: the CT (GPIO34) current path end to end, as the firmware runs it.
//   pin mV (analogReadMilliVolts) -> AdcChannel::read(): mv / 1000 * factor
//   -> MeasurementEngine despike (5-point median) -> PowerCalculator::compute (mean removal, RMS)
// Locks: 100 A per V RMS for the SCT-013-100 (internal burden, no extra burden factor, no sqrt2,
// no double scaling), bias removal, whole 50 Hz cycles in the 800 x 250 us window, and
// replays 5 REAL idle windows captured on 2026-11-28 (fw 1.7.3, `meter raw i`), checking that
// the firmware's on-device Irms equals this host recomputation of the same samples.
// Build & run (from this folder):
//   g++ -std=c++17 -O2 -I. -I../../smartcharge_wallbox/src test_ct_scaling.cpp
//       ../../smartcharge_wallbox/src/metering/PowerCalculator.cpp -o t && ./t
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "config.h"
#include "metering/PowerCalculator.h"

static const double M_PI_ = 3.14159265358979323846;
static int failures = 0, checks = 0;
static void check(bool ok, const char* what, double got) {
  checks++;
  if (!ok) failures++;
  printf("%s  %-66s (%.4f)\n", ok ? "PASS" : "FAIL", what, got);
}

// Same 5-point median as MeasurementEngine::despike.
static std::vector<float> despike(const std::vector<float>& x) {
  std::vector<float> y(x.size());
  const int n = (int)x.size();
  for (int k = 0; k < n; k++) {
    float v[5];
    for (int j = 0; j < 5; j++) { int i = k + j - 2; i = i < 0 ? 0 : (i >= n ? n - 1 : i); v[j] = x[i]; }
    std::sort(v, v + 5);
    y[k] = v[2];
  }
  return y;
}

// The firmware conversion (AdcChannel::read) applied to integer pin millivolts.
static std::vector<float> toAmps(const std::vector<int>& mv, float factor) {
  std::vector<float> a(mv.size());
  for (size_t k = 0; k < mv.size(); k++) a[k] = (uint16_t)mv[k] / 1000.0f * factor;
  return a;
}

static float pipelineIrms(const std::vector<int>& mv, const std::vector<uint32_t>& t, float factor) {
  std::vector<float> i = despike(toAmps(mv, factor));
  std::vector<float> v(i.size(), 0.0f);
  return PowerCalculator::compute(v.data(), i.data(), t.data(), (int)i.size()).irms;
}

static double rmsMv(const std::vector<int>& mv) {
  double m = 0, s = 0;
  for (int x : mv) m += x;
  m /= mv.size();
  for (int x : mv) s += (x - m) * (x - m);
  return std::sqrt(s / mv.size());
}

int main() {
  const int N = (int)cfg::kWindowSamples;
  const float F = cfg::ctNominalAPerV("SCT-013-100");
  std::vector<uint32_t> t(N);
  for (int k = 0; k < N; k++) t[k] = k * cfg::kSampleIntervalUs;

  // 0) Configuration: 100 A/V nominal, 800 samples x 250 us = 200 ms = exactly 10 mains cycles.
  check(F == 100.0f, "SCT-013-100 nominal scale = 100 A per V RMS", F);
  check(cfg::kCarCtNominalAPerV == 100.0f, "default EV CT factor = 100 A/V", cfg::kCarCtNominalAPerV);
  const double cycles = N * cfg::kSampleIntervalUs * 1e-6 * cfg::kNominalFrequency;
  check(std::fabs(cycles - std::round(cycles)) < 1e-9 && cycles >= 10, "window = whole number of 50 Hz cycles (10)", cycles);

  // 1) 90 mV RMS 50 Hz on a 1650 mV bias -> 9.00 A, at any phase (whole-cycle window).
  double worst = 0;
  for (int ph = 0; ph < 12; ph++) {
    std::vector<int> mv(N);
    for (int k = 0; k < N; k++)
      mv[k] = (int)std::lround(1650 + 90 * std::sqrt(2.0) * std::sin(2 * M_PI_ * 50 * t[k] * 1e-6 + ph * M_PI_ / 6));
    worst = std::max(worst, std::fabs(pipelineIrms(mv, t, F) - 9.0) / 9.0);
  }
  check(worst < 0.002, "90 mV RMS 50 Hz -> 9.00 A (+-0.2 %, 12 phases)", worst * 100);

  // 2) Full scale: 1 V RMS -> 100 A; 20 A charging = 200 mV RMS -> 20 A.
  for (double vr : {1000.0, 200.0}) {
    std::vector<int> mv(N);
    for (int k = 0; k < N; k++) mv[k] = (int)std::lround(1650 + vr * std::sqrt(2.0) * std::sin(2 * M_PI_ * 50 * t[k] * 1e-6));
    const float a = pipelineIrms(mv, t, F);
    char what[96];
    snprintf(what, sizeof(what), "%.0f mV RMS -> %.0f A (+-0.3 %%)", vr, vr / 10);
    check(std::fabs(a - vr / 10) / (vr / 10) < 0.003, what, a);
  }

  // 3) Bias removal: a flat 1650 mV pin (no current) -> 0 A; bias value does not matter.
  for (int bias : {1400, 1650, 1950}) {
    std::vector<int> mv(N, bias);
    check(pipelineIrms(mv, t, F) < 1e-3, "flat DC bias -> 0 A (mean removed)", bias);
  }

  // 4) ADC quantisation alone (+-1 mV LSB-ish dither) stays far below 1 A: 1 mV RMS -> 0.1 A.
  {
    std::vector<int> mv(N);
    unsigned s = 12345;
    for (int k = 0; k < N; k++) { s = s * 1103515245u + 12345u; mv[k] = 1650 + (int)((s >> 16) % 3) - 1; }
    check(pipelineIrms(mv, t, F) < 0.1, "+-1 mV pin dither -> < 0.1 A", pipelineIrms(mv, t, F));
  }

  // 5) Replay REAL idle windows: firmware Irms == host recomputation; amps == pin mV RMS x 0.1.
  std::ifstream in("real_idle_windows_20261128.txt");
  std::string line;
  int windows = 0;
  double maxFwDiff = 0, maxScaleDiff = 0, minMv = 1e9, maxMv = 0;
  while (std::getline(in, line)) {
    if (line.rfind("W ", 0) != 0) continue;
    std::istringstream h(line.substr(2));
    double fwIrms, factor;
    int n;
    h >> fwIrms >> factor >> n;
    std::vector<int> mv(n);
    std::vector<uint32_t> ts(n);
    std::getline(in, line);
    std::istringstream a(line);
    for (int& x : mv) a >> x;
    std::getline(in, line);
    std::istringstream b(line);
    for (uint32_t& x : ts) b >> x;
    const float host = pipelineIrms(mv, ts, (float)factor);
    // Same RMS on the despiked mV (independent of the factor path).
    std::vector<float> d = despike(std::vector<float>(mv.begin(), mv.end()));
    std::vector<int> di(d.begin(), d.end());
    const double pin = rmsMv(di);
    maxFwDiff = std::max(maxFwDiff, std::fabs(host - fwIrms) / fwIrms);
    maxScaleDiff = std::max(maxScaleDiff, std::fabs(host - pin / 1000 * factor) / host);
    minMv = std::min(minMv, pin);
    maxMv = std::max(maxMv, pin);
    windows++;
  }
  check(windows == 5, "real idle windows loaded", windows);
  check(maxFwDiff < 0.01, "real windows: on-device Irms == host pipeline (< 1 %)", maxFwDiff * 100);
  check(maxScaleDiff < 0.005, "real windows: Irms == despiked pin mV RMS x 100 A/V / 1000", maxScaleDiff * 100);
  check(minMv > 60 && maxMv < 130, "real windows: pin noise 60-130 mV RMS (=> the ~9 A is at the pin)", (minMv + maxMv) / 2);

  printf("\n%d checks, %d failure(s)\n", checks, failures);
  return failures ? 1 : 0;
}
