// Host test: PowerCalculator on REAL bench samples (sensor_test dump, mains on,
// relay OFF) + synthetic signals.
// Build & run (from this folder):
//   g++ -std=c++17 -Wall -Wextra -I. -I../../smartcharge_wallbox/src test_power_calc.cpp
//       ../../smartcharge_wallbox/src/metering/PowerCalculator.cpp -o t && ./t ../../test_results/sensor_dump_rewired.csv
#include <cstdio>
#include <vector>

#include "metering/PowerCalculator.h"

static int failures = 0, checks = 0;
static void check(bool ok, const char* what, double got) {
  checks++;
  if (!ok) failures++;
  printf("%s  %-58s (%.4f)\n", ok ? "PASS" : "FAIL", what, got);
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

int main(int argc, char** argv) {
  const int N = 800;
  const double fs = 4003.0;
  std::vector<uint32_t> t(N);
  for (int k = 0; k < N; k++) t[k] = (uint32_t)(k * 1e6 / fs);

  // 1) Synthetic: 230 V / 10 A, PF 1, 50 Hz, + one-sample spikes on V.
  {
    std::vector<float> v(N), i(N);
    for (int k = 0; k < N; k++) {
      const double ph = 2 * 3.14159265358979 * 50 * t[k] * 1e-6;
      v[k] = 1.65f + 230 * 1.41421356 * sin(ph);
      i[k] = 1.65f + 10 * 1.41421356 * sin(ph);
      if (k % 37 == 0) v[k] += 150;  // spikes cross zero
    }
    auto r = PowerCalculator::compute(despike(v).data(), despike(i).data(), t.data(), N);
    check(fabs(r.freqHz - 50) < 0.1, "synthetic + spikes: frequency 50 Hz", r.freqHz);
    check(fabs(r.vrms - 230) / 230 < 0.005, "synthetic + spikes: Vrms 230 V (<0.5 %)", r.vrms);
    check(fabs(r.activeW - 2300) / 2300 < 0.01, "synthetic: P 2300 W (<1 %)", r.activeW);
    check(fabs(r.pf - 1) < 0.01, "synthetic: PF 1.0", r.pf);
  }
  // 2) Real bench window(s).
  if (argc > 1) {
    FILE* f = fopen(argv[1], "r");
    if (!f) { printf("cannot open %s\n", argv[1]); return 1; }
    std::vector<float> v, i;
    int a, b, c;
    while (fscanf(f, "%d,%d,%d", &a, &b, &c) == 3) { i.push_back(a / 1000.0f * 50.0f); v.push_back(b / 1000.0f * 869.1f); }
    fclose(f);
    if ((int)v.size() >= N) {
      v.resize(N); i.resize(N);
      auto r = PowerCalculator::compute(despike(v).data(), despike(i).data(), t.data(), N);
      check(r.freqHz > 49.5 && r.freqHz < 50.5, "real window: frequency 49.5-50.5 Hz", r.freqHz);
      check(r.vrms > 215 && r.vrms < 240, "real window: Vrms plausible (215-240 V)", r.vrms);
      check(r.irms < 0.3, "real window: car Irms (no load) < 0.3 A after despike", r.irms);
      auto raw = PowerCalculator::compute(v.data(), i.data(), t.data(), N);
      printf("      (without despike: Irms %.3f A, f %.2f Hz)\n", raw.irms, raw.freqHz);
    }
  }
  printf("\n%d checks, %d failure(s)\n", checks, failures);
  return failures ? 1 : 0;
}
