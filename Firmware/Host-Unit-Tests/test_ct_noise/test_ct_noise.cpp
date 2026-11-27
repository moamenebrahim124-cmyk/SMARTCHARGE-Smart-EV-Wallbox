// Host tests: CT noise-floor handling (metering/CtNoiseFloor.h) and the
// BELOW_NOISE_FLOOR channel state. Uses the real PowerCalculator on
// synthesized 50 Hz signals with the bench noise level (24 mV RMS = 2.4 A).
//   g++ -std=c++17 -I../../smartcharge_wallbox/src test_ct_noise.cpp ../../smartcharge_wallbox/src/metering/PowerCalculator.cpp -o t && ./t
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>

#include "metering/ChannelValidity.h"
#include "metering/CtNoiseFloor.h"
#include "metering/PowerCalculator.h"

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
constexpr uint32_t TS = 250;  // µs, 4 kHz
static float gv[N], gi[N];
static uint32_t gt[N];

// v: 230 V 50 Hz (or f); i: amps RMS at 0° + white noise (A RMS) + DC.
static void synth(float iA, float noiseA, float f = 50.0f, float dc = 0.0f, uint32_t seed = 1) {
  std::mt19937 rng(seed);
  std::normal_distribution<float> nd(0.0f, noiseA);
  for (int k = 0; k < N; k++) {
    gt[k] = k * TS;
    const double t = gt[k] * 1e-6;
    gv[k] = 230.0f * 1.41421356f * (float)std::sin(2 * 3.14159265358979 * f * t);
    gi[k] = dc + iA * 1.41421356f * (float)std::sin(2 * 3.14159265358979 * f * t) + (noiseA > 0 ? nd(rng) : 0.0f);
  }
}

int main() {
  test("whole cycles: 200 ms at 50.0 Hz keeps all 800 samples (10 periods)", [] {
    synth(10, 0);
    CHECK(ctnf::wholeCycleCount(gt, N, 50.0f) == N);
  });

  test("whole cycles: at 49.7 Hz the window is cut to 9 periods (181 ms)", [] {
    synth(10, 0, 49.7f);
    const int n = ctnf::wholeCycleCount(gt, N, 49.7f);
    CHECK(n < N);
    CHECK(std::fabs(n * TS / 1e6 - 9 / 49.7) < 0.0005);
  });

  test("whole cycles: implausible frequency -> full window", [] {
    synth(10, 0);
    CHECK(ctnf::wholeCycleCount(gt, N, NAN) == N);
    CHECK(ctnf::wholeCycleCount(gt, N, 5.0f) == N);
  });

  test("whole cycles remove the partial-cycle error at 49.7 Hz with a DC offset", [] {
    synth(10, 0, 49.7f, 1.0f);
    const auto full = PowerCalculator::compute(gv, gi, gt, N);
    const auto whole = PowerCalculator::compute(gv, gi, gt, ctnf::wholeCycleCount(gt, N, 49.7f));
    CHECK(std::fabs(whole.irms - 10.0f) < 0.02f);
    CHECK(std::fabs(whole.irms - 10.0f) <= std::fabs(full.irms - 10.0f) + 1e-4f);
  });

  test("boot zero: 20 idle windows give offset and noise floor; OK", [] {
    ctnf::BootZero z;
    for (int w = 0; w < 19; w++) z.add(1660.0f + (w % 3), 2.4f);
    CHECK(z.state() == ctnf::ZeroState::Collecting);
    CHECK(z.noiseA() == 0.0f);  // no correction before the capture is complete
    z.add(1661.0f, 2.4f);
    CHECK(z.ok());
    CHECK(std::fabs(z.offsetMv() - 1661.0f) < 1.0f);
    CHECK(std::fabs(z.noiseA() - 2.4f) < 1e-3f);
  });

  test("boot zero: a real current at boot (e.g. welded contactor, 9 A) is rejected -> no correction", [] {
    ctnf::BootZero z;
    for (int w = 0; w < ctnf::kBootWindows; w++) z.add(1660.0f, 9.0f);
    CHECK(z.state() == ctnf::ZeroState::RejectedHigh);
    CHECK(z.noiseA() == 0.0f);
    CHECK(std::strcmp(ctnf::wire(z.state()), "REJECTED_HIGH") == 0);
  });

  test("boot zero: bias drift is flagged beyond 60 mV", [] {
    ctnf::BootZero z;
    for (int w = 0; w < ctnf::kBootWindows; w++) z.add(1660.0f, 2.0f);
    CHECK(!z.biasDrift(1700.0f));
    CHECK(z.biasDrift(1740.0f));
    CHECK(z.biasDrift(1590.0f));
  });

  test("bench noise (2.4 A RMS) with no load: below the noise floor, never a value", [] {
    int below = 0;
    for (uint32_t s = 1; s <= 50; s++) {
      synth(0, 2.4f, 50, 0, s);
      const auto r = PowerCalculator::compute(gv, gi, gt, N);
      const auto c = ctnf::correct(r.irms, 2.4f, 1.0f);
      below += c.belowFloor && c.a == 0.0f;
    }
    CHECK(below == 50);
  });

  test("real 10 A under 2.4 A noise: each 200 ms window within 3 %, 20-window mean within 1 %", [] {
    double sum = 0;
    for (uint32_t s = 1; s <= 20; s++) {
      synth(10, 2.4f, 50, 0, s);
      const auto r = PowerCalculator::compute(gv, gi, gt, N);
      const auto c = ctnf::correct(r.irms, 2.4f, 1.0f);
      CHECK(!c.belowFloor);
      CHECK(std::fabs(c.a - 10.0f) < 0.3f);  // single window: signal x noise cross term
      CHECK(r.irms > c.a);                   // raw reading is inflated by the noise
      sum += c.a;
    }
    CHECK(std::fabs(sum / 20 - 10.0) < 0.1);
  });

  test("16 A under 2.4 A noise within 1 %; power factor of a resistive load stays ~1", [] {
    synth(16, 2.4f, 50, 0, 7);
    const auto r = PowerCalculator::compute(gv, gi, gt, N);
    const auto c = ctnf::correct(r.irms, 2.4f, 1.0f);
    CHECK(std::fabs(c.a - 16.0f) < 0.16f);
    CHECK(std::fabs(r.activeW - 230.0f * 16.0f) / (230.0f * 16.0f) < 0.01f);  // noise is uncorrelated with V
  });

  test("deadband = max(cut-off, 1.5 x noise); quiet wiring keeps the 1 A cut-off", [] {
    CHECK(std::fabs(ctnf::deadbandA(2.4f, 1.0f) - 3.6f) < 1e-4f);
    CHECK(ctnf::deadbandA(0.2f, 1.0f) == 1.0f);
    CHECK(ctnf::deadbandA(0.0f, 1.0f) == 1.0f);
  });

  test("a current just below the deadband is NOT shown (documented limit)", [] {
    const auto c = ctnf::correct(3.3f, 2.4f, 1.0f);  // sqrt(3.3^2-2.4^2)=2.26 < 3.6
    CHECK(c.belowFloor);
    CHECK(c.a == 0.0f);
  });

  test("no noise floor (capture rejected / quiet): plain cut-off behaviour", [] {
    CHECK(ctnf::correct(0.5f, 0.0f, 1.0f).belowFloor);
    const auto c = ctnf::correct(6.0f, 0.0f, 1.0f);
    CHECK(!c.belowFloor && c.a == 6.0f);
    CHECK(ctnf::correct(NAN, 2.4f, 1.0f).belowFloor);
  });

  test("BELOW_NOISE_FLOOR is a valid (non-fault) channel state with its own wire name", [] {
    CHECK(chv::valid(chv::State::BelowNoiseFloor));
    CHECK(std::strcmp(chv::wire(chv::State::BelowNoiseFloor), "BELOW_NOISE_FLOOR") == 0);
    CHECK(!chv::valid(chv::State::NotInstalled));
  });

  std::printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
