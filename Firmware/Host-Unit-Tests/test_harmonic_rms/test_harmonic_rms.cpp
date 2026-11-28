// Host tests (v1.8.0): 50 Hz + odd-harmonic current (metering/HarmonicRms.h).
//   g++ -std=c++17 -I../../smartcharge_wallbox/src test_harmonic_rms.cpp -o t && ./t
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <random>
#include <sstream>
#include <string>
#include <vector>

#include "metering/CtNoiseFloor.h"
#include "metering/HarmonicRms.h"

static int failures = 0, checks = 0;
#define CHECK(cond)                                                 \
  do {                                                              \
    ++checks;                                                       \
    if (!(cond)) {                                                  \
      ++failures;                                                   \
      std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); \
    }                                                               \
  } while (0)
static void test(const char* name, void (*fn)()) {
  const int before = failures;
  fn();
  std::printf("%s  %s\n", failures == before ? "PASS" : "FAIL", name);
}

constexpr int N = 800;
constexpr double PI = 3.14159265358979323846;
static float gx[N];
static uint32_t gt[N];

// Load: fundamental i1 (A RMS) + odd harmonics as fractions of i1, plus white noise (A RMS), DC bias.
static void synth(double i1, double f, double h3, double h5, double h7, double noise, uint32_t seed, double dc = 0) {
  std::mt19937 rng(seed);
  std::normal_distribution<double> nd(0.0, noise > 0 ? noise : 1.0);
  std::uniform_real_distribution<double> ph(0, 2 * PI);
  const double p1 = ph(rng), p3 = ph(rng), p5 = ph(rng), p7 = ph(rng);
  for (int k = 0; k < N; k++) {
    gt[k] = k * 250 + (k % 7 == 3 ? 3 : 0);  // small pacing jitter as on the ESP32
    const double t = gt[k] * 1e-6, w = 2 * PI * f, a = std::sqrt(2.0) * i1;
    gx[k] = (float)(dc + a * (std::sin(w * t + p1) + h3 * std::sin(3 * w * t + p3) + h5 * std::sin(5 * w * t + p5) +
                              h7 * std::sin(7 * w * t + p7)) +
                    (noise > 0 ? nd(rng) : 0.0));
  }
}
static float filtered(double f) {
  const int n = ctnf::wholeCycleCount(gt, N, (float)f);
  return hrms::compute(gx, gt, n, (float)f).rms;
}
static float broadband() {
  double m = 0, s = 0;
  for (int k = 0; k < N; k++) m += gx[k];
  m /= N;
  for (int k = 0; k < N; k++) s += (gx[k] - m) * (gx[k] - m);
  return (float)std::sqrt(s / N);
}
static double trueRms(double i1, double h3, double h5, double h7) { return i1 * std::sqrt(1 + h3 * h3 + h5 * h5 + h7 * h7); }

int main() {
  test("sync frequency: ZMPT value when mains present (47-53 Hz), else 50 Hz", [] {
    CHECK(hrms::syncFrequency(true, 49.7f) == 49.7f);
    CHECK(hrms::syncFrequency(false, 49.7f) == 50.0f);  // No AC: fallback
    CHECK(hrms::syncFrequency(true, 100.0f) == 50.0f);  // implausible: fallback
    CHECK(hrms::syncFrequency(true, NAN) == 50.0f);
  });

  test("pure 6 A at 50 Hz within 0.5 %; DC bias rejected", [] {
    synth(6, 50, 0, 0, 0, 0, 1, 1.65);
    CHECK(std::fabs(filtered(50) - 6) / 6 < 0.005);
  });

  test("real 6 A with 3rd/5th/7th harmonics (30/12/6 %) within 2 % at 50.0 and 49.7 Hz", [] {
    for (double f : {50.0, 49.7, 50.3}) {
      synth(6, f, 0.30, 0.12, 0.06, 0, 2);
      const double tr = trueRms(6, 0.30, 0.12, 0.06);
      const double e = std::fabs(filtered(f) - tr) / tr;
      std::printf("    6 A + harmonics @ %.1f Hz: true %.3f A, filtered %.3f A (%.2f %%)\n", f, tr, filtered(f), e * 100);
      CHECK(e < 0.02);
    }
  });

  test("real 32 A with harmonics + 1.48 A broadband noise within 2 %", [] {
    synth(32, 50, 0.20, 0.08, 0.04, 1.48, 3);
    const double tr = trueRms(32, 0.20, 0.08, 0.04);
    CHECK(std::fabs(filtered(50) - tr) / tr < 0.02);
  });

  test("6 A with harmonics + 1.48 A broadband noise within 2 %", [] {
    double worst = 0;
    for (uint32_t s = 10; s < 30; s++) {
      synth(6, 50, 0.30, 0.12, 0.06, 1.48, s);
      const double tr = trueRms(6, 0.30, 0.12, 0.06);
      worst = std::max(worst, std::fabs(filtered(50) - tr) / tr);
    }
    std::printf("    worst error over 20 noisy windows: %.2f %%\n", worst * 100);
    CHECK(worst < 0.02);
  });

  test("measured broadband idle noise (1.48 A = 14.8 mV, closed-box margin 3 A) -> filtered well below 1 A", [] {
    for (double noise : {1.48, 3.0}) {
      double worst = 0, sumB = 0;
      for (uint32_t s = 100; s < 300; s++) {
        synth(0, 50, 0, 0, 0, noise, s);
        sumB += broadband();
        worst = std::max(worst, (double)filtered(50));
      }
      std::printf("    white noise %.2f A broadband (%.1f mV): filtered worst of 200 windows %.3f A (%.2f mV)\n",
                  sumB / 200, sumB / 200 * 10, worst, worst * 10);
      CHECK(worst < 0.5 * noise / 1.48 * 1.0);  // ~0.1x expected; generous bound
      CHECK(worst < 1.0);
    }
  });

  test("real idle windows from the ESP32 (2026-11-28, USB, 92 mV broadband): >= 3.3x reduction (< 1 A NOT reached on this old capture)", [] {
    std::ifstream in("../test_ct_scaling/real_idle_windows_20261128.txt");
    std::string line;
    int windows = 0;
    double worstF = 0, sumB = 0;
    while (std::getline(in, line)) {
      if (line.rfind("W ", 0) != 0) continue;
      std::istringstream h(line.substr(2));
      double fw, factor;
      int n;
      h >> fw >> factor >> n;
      std::vector<float> a(n);
      std::vector<uint32_t> ts(n);
      std::getline(in, line);
      std::istringstream av(line);
      for (float& x : a) { double mv; av >> mv; x = (float)(mv / 1000.0 * factor); }
      std::getline(in, line);
      std::istringstream tv(line);
      for (uint32_t& x : ts) tv >> x;
      // 5-point median despike, as MeasurementEngine::despike
      std::vector<float> d(a);
      for (int k = 2; k < n - 2; k++) {
        float w[5] = {a[k - 2], a[k - 1], a[k], a[k + 1], a[k + 2]};
        std::sort(w, w + 5);
        d[k] = w[2];
      }
      const int nc = ctnf::wholeCycleCount(ts.data(), n, 50.0f);
      const float f = hrms::compute(d.data(), ts.data(), nc, 50.0f).rms;
      const auto hr = hrms::compute(d.data(), ts.data(), nc, 50.0f);
      std::printf("    window %d: broadband (firmware) %.2f A, filtered %.3f A  [h1 %.3f h3 %.3f h5 %.3f h7 %.3f]\n", windows, fw, f, hr.h[0], hr.h[1], hr.h[2], hr.h[3]);
      worstF = std::max(worstF, (double)f);
      CHECK(f < 0.3 * fw);  // reduction >= 3.3x on every real window
      sumB += fw;
      windows++;
    }
    CHECK(windows == 5);
    std::printf("    mean broadband %.2f A (%.1f mV) -> worst filtered %.3f A (%.2f mV)\n", sumB / 5, sumB / 5 * 10, worstF, worstF * 10);
    // Old USB capture (92 mV, before the ground fixes): the < 1 A target is NOT met here (up to 2.5 A);
    // asserted: the filter removes >= 3.5x of the real (non-white) noise. The < 1 A target is checked
    // on hardware with today's wiring (capture over serial after the v1.8.0 flash).
    CHECK(worstF < 3.0);
  });

  std::printf("\n%d checks, %d failures\n", checks, failures);
  return failures ? 1 : 0;
}
