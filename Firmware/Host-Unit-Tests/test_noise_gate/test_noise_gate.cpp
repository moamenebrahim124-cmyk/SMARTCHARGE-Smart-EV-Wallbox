// Host tests (v1.8.0): statistical CT noise gate with hysteresis (metering/CtNoiseFloor.h),
// "no energy from noise", and the sensor-fault -> coil OFF <= 2 s timing budget of the
// relay-live (no-load test) build. Uses the real PowerCalculator on synthesized windows.
//   g++ -std=c++17 -I../../smartcharge_wallbox/src test_noise_gate.cpp ../../smartcharge_wallbox/src/metering/PowerCalculator.cpp -o t && ./t
#define DEMO_MODE 1          // the v1.8.0 no-load test build
#define RELAY_HW_DISABLED 0  // relay live
#include <cmath>
#include <cstdio>
#include <random>

#include "config.h"
#include "core/CoilInterlock.h"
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
constexpr uint32_t TS = 250;
static float gv[N], gi[N];
static uint32_t gt[N];
// 230 V 50 Hz; current iA RMS 50 Hz + white noise (A RMS, = pin mV x 0.1 at 100 A/V).
static void synth(float iA, float noiseA, uint32_t seed) {
  std::mt19937 rng(seed);
  std::normal_distribution<float> nd(0.0f, noiseA);
  for (int k = 0; k < N; k++) {
    gt[k] = k * TS;
    const double t = gt[k] * 1e-6, w = 2 * 3.14159265358979323846 * 50.0;
    gv[k] = (float)(230.0 * std::sqrt(2.0) * std::sin(w * t));
    gi[k] = (float)(iA * std::sqrt(2.0) * std::sin(w * t)) + (noiseA > 0 ? nd(rng) : 0.0f);
  }
}
static float windowIrms(float iA, float noiseA, uint32_t seed) {
  synth(iA, noiseA, seed);
  return PowerCalculator::compute(gv, gi, gt, N).irms;
}

int main() {
  // Idle noise level of the production build measured on 2026-11-28 (case g/h): ~14.8 mV = 1.48 A.


  test("idle statistics: mean, sample sigma and max of 20 window RMS values", [] {
    ctnf::BootZero z;
    const float a[5] = {1.0f, 1.2f, 1.4f, 1.2f, 1.2f};
    for (int w = 0; w < ctnf::kBootWindows; w++) z.add(1660.0f, a[w % 5]);
    CHECK(z.ok());
    CHECK(std::fabs(z.meanA() - 1.2f) < 1e-4f);
    // sample sigma of {1.0,1.2,1.4,1.2,1.2} x4: var = 0.08/19*... computed exactly:
    double s = 0, s2 = 0;
    for (int w = 0; w < 20; w++) { s += a[w % 5]; s2 += a[w % 5] * a[w % 5]; }
    const double sig = std::sqrt((s2 - s * s / 20) / 19);
    CHECK(std::fabs(z.sigmaA() - sig) < 1e-4);
    CHECK(std::fabs(z.maxWindowA() - 1.4f) < 1e-6f);
  });

  test("gate floor (OFF threshold) = max(cut-off, mean + k sigma, max idle)", [] {
    CHECK(std::fabs(ctnf::gateFloorA(1.2f, 0.1f, 1.3f, 4.0f, 1.0f) - 1.6f) < 1e-5f);  // mu+4s wins
    CHECK(std::fabs(ctnf::gateFloorA(1.2f, 0.01f, 1.5f, 4.0f, 1.0f) - 1.5f) < 1e-5f); // max idle wins
    CHECK(std::fabs(ctnf::gateFloorA(0.2f, 0.01f, 0.3f, 4.0f, 1.0f) - 1.0f) < 1e-5f); // cut-off wins
    CHECK(std::fabs(ctnf::gateFloorA(NAN, NAN, -1.0f, 4.0f, 1.0f) - 1.0f) < 1e-5f);   // no capture: cut-off
  });

  test("idle noise (1.48 A RMS) never opens the gate over 2000 windows: no energy accumulated", [] {
    ctnf::BootZero z;
    for (int w = 0; w < ctnf::kBootWindows; w++) z.add(1660.0f, windowIrms(0, 1.48f, 100 + w));
    CHECK(z.ok());
    ctnf::NoiseGate g;
    g.configure(ctnf::gateFloorA(z.meanA(), z.sigmaA(), z.maxWindowA(), ctnf::kGateSigmaDefault, 1.0f),
                ctnf::kGateHystDefault);
    EnergyMeter e;
    int opened = 0;
    for (int w = 0; w < 2000; w++) {
      synth(0, 1.48f, 5000 + w);
      const auto r = PowerCalculator::compute(gv, gi, gt, N);
      const auto c = g.apply(r.irms, z.noiseA());
      if (!c.belowFloor) opened++;
      const auto st = chv::finishCurrent(chv::State::Ok, c.a);
      e.add(chv::windowPowerW(chv::State::Ok, st, c.a, c.belowFloor ? 0.0f : r.activeW), 200);
    }
    std::printf("    gate ON %.3f A (mu %.3f, sigma %.4f, max %.3f), windows opened %d / 2000\n", g.onA(), z.meanA(),
                z.sigmaA(), z.maxWindowA(), opened);
    CHECK(opened == 0);
    CHECK(e.wh() == 0.0);
  });

  test("below the gate: value 0 and flagged (never a bare 0.00 A); raw RMS kept by the caller", [] {
    ctnf::NoiseGate g;
    g.configure(2.0f, 0.2f);
    const auto c = g.apply(1.5f, 1.48f);
    CHECK(c.belowFloor);
    CHECK(c.a == 0.0f);
    CHECK(g.apply(NAN, 1.48f).belowFloor);
  });

  test("hysteresis: opens at T_on = F(1+h), stays open down to T_off = F, closes below F", [] {
    ctnf::NoiseGate g;
    g.configure(2.0f, 0.2f);  // F = T_off = 2.0 A, T_on = 2.4 A
    CHECK(g.apply(2.3f, 0).belowFloor);
    CHECK(!g.apply(2.5f, 0).belowFloor);
    CHECK(!g.apply(2.1f, 0).belowFloor);  // inside the band: stays open
    CHECK(g.apply(1.9f, 0).belowFloor);   // below T_off: closed
    CHECK(g.apply(2.3f, 0).belowFloor);   // must reach T_on again
    CHECK(std::fabs(g.offA() - 2.0f) < 1e-5f);
    CHECK(std::fabs(g.onA() - 2.4f) < 1e-5f);
  });

  test("after a real current stops, idle noise closes the gate (band is above the noise)", [] {
    ctnf::BootZero z;
    for (int w = 0; w < ctnf::kBootWindows; w++) z.add(1660.0f, windowIrms(0, 1.48f, 300 + w));
    ctnf::NoiseGate g;
    g.configure(ctnf::gateFloorA(z.meanA(), z.sigmaA(), z.maxWindowA(), 4.0f, 1.0f), 0.2f);
    CHECK(!g.apply(windowIrms(6.0f, 1.48f, 11), z.noiseA()).belowFloor);  // real 6 A: open
    int stillOpen = 0;
    for (int w = 0; w < 500; w++)
      if (!g.apply(windowIrms(0, 1.48f, 9000 + w), z.noiseA()).belowFloor) stillOpen++;
    CHECK(stillOpen == 0);
  });

  test("hysteresis is clamped to 0..0.5", [] {
    ctnf::NoiseGate g;
    g.configure(2.0f, 0.9f);
    CHECK(std::fabs(g.hyst() - ctnf::kGateHystMax) < 1e-6f);
    g.configure(2.0f, -1.0f);
    CHECK(g.hyst() == ctnf::kGateHystMin);
  });

  test("a real 6 A current above the noise passes, quadrature-corrected within 2 %", [] {
    ctnf::NoiseGate g;
    g.configure(1.8f, 0.2f);
    const float raw = windowIrms(6.0f, 1.48f, 7);
    const auto c = g.apply(raw, 1.48f);
    CHECK(!c.belowFloor);
    CHECK(std::fabs(c.a - 6.0f) / 6.0f < 0.02f);
  });

  test("overcurrent is not hidden by the gate (32 A passes unchanged within 1 %)", [] {
    ctnf::NoiseGate g;
    g.configure(1.8f, 0.2f);
    const auto c = g.apply(windowIrms(32.0f, 1.48f, 9), 1.48f);
    CHECK(!c.belowFloor);
    CHECK(std::fabs(c.a - 32.0f) / 32.0f < 0.01f);
  });

  test("relay-live build: sensor fault -> coil OFF budget <= 2000 ms", [] {
    static_assert(RELAY_LIVE, "test must see the relay-live profile");
    const uint32_t debounce = cfg::kSensorFaultWindows * cfg::kWindowPeriodMaxMs;  // invalid windows to raise the fault
    const uint32_t loopMax = 100;  // loop() + relay.service() (guard period kCoilGuardPeriodMs)
    std::printf("    %d windows x %u ms + %u ms = %u ms; stale backstop %u ms + guard %u ms\n", cfg::kSensorFaultWindows,
                (unsigned)cfg::kWindowPeriodMaxMs, (unsigned)loopMax, (unsigned)(debounce + loopMax),
                (unsigned)cfg::kMeasurementStaleMs, (unsigned)cfg::kCoilGuardPeriodMs);
    CHECK(debounce + loopMax <= 2000);
    CHECK(cfg::kMeasurementStaleMs + cfg::kCoilGuardPeriodMs <= 2000);
    CHECK(cfg::kCoilHeartbeatMs + cfg::kCoilGuardPeriodMs < 2000);  // loop hang: guard drop (v1.8.0: < 2000 ms)
  });

  test("coil interlock: a stale measurement drops the coil at kMeasurementStaleMs", [] {
    CoilInterlock lock(CoilLimits{cfg::kCoilHeartbeatMs, cfg::kMeasurementStaleMs, cfg::kDemoRelayHardLimitMs});
    CoilInputs in;
    in.hwEnabled = true;
    in.logicOn = true;
    in.gridPresent = true;
    in.haveWindow = true;
    in.lastValidWindowMs = 1000;
    in.nowMs = 1000;
    in.heartbeatMs = 1000;
    lock.evaluate(in);
    CHECK(lock.outputOn());
    in.nowMs = in.heartbeatMs = 1000 + cfg::kMeasurementStaleMs - 1;
    lock.evaluate(in);
    CHECK(lock.outputOn());
    in.nowMs = in.heartbeatMs = 1000 + cfg::kMeasurementStaleMs + 1;
    lock.evaluate(in);
    CHECK(!lock.outputOn());
  });

  test("adaptive floor: boot capture of 20 windows, then the gate floor = max(mean + 4 sigma, max)", [] {
    ctnf::AdaptiveFloor f;
    CHECK(f.floorA(4) == ctnf::kGateMaxA);  // before any capture: the 1.0 A cap (never higher)
    for (int w = 0; w < ctnf::kBootWindows; w++) f.window(0.10f + 0.01f * (w % 3), true, 1000 + 200 * w);
    CHECK(f.stats().valid && f.stats().fromBoot && f.stats().captures == 1);
    CHECK(f.floorA(4) <= ctnf::kGateMaxA);
    CHECK(f.floorA(4) >= f.stats().maxA);
    CHECK(!f.calibrationRequired(4));
  });

  test("adaptive floor: re-captured after 60 s idle with the coil OFF (closed enclosure, no reboot)", [] {
    ctnf::AdaptiveFloor f;
    uint32_t t = 0;
    for (int w = 0; w < ctnf::kBootWindows; w++, t += 200) f.window(0.10f, true, t);
    const float before = f.floorA(4);
    // enclosure closed: noise rises to ~0.4 A; idle for 60 s, then 20 windows are re-captured
    for (int w = 0; w < 400; w++, t += 200) f.window(0.40f + 0.02f * (w % 2), true, t);
    CHECK(f.stats().captures == 2);
    CHECK(!f.stats().fromBoot);
    CHECK(f.floorA(4) > before);
    CHECK(f.floorA(4) >= 0.42f && f.floorA(4) <= ctnf::kGateMaxA);
  });

  test("adaptive floor: a session (coil ON) never feeds the floor; an interrupted capture is discarded", [] {
    ctnf::AdaptiveFloor f;
    uint32_t t = 0;
    for (int w = 0; w < ctnf::kBootWindows; w++, t += 200) f.window(0.10f, true, t);
    for (int w = 0; w < 305; w++, t += 200) f.window(0.10f, true, t);  // 61 s idle -> capture starts
    for (int w = 0; w < 5; w++, t += 200) f.window(0.10f, true, t);    // part of a capture
    for (int w = 0; w < 300; w++, t += 200) f.window(16.0f, false, t);  // session: 16 A load
    CHECK(f.stats().captures == 1);  // nothing committed from the session
    CHECK(f.floorA(4) < 0.2f);
  });

  test("adaptive floor: periodic re-capture every 10 min while idle", [] {
    ctnf::AdaptiveFloor f;
    uint32_t t = 0;
    for (int w = 0; w < ctnf::kBootWindows; w++, t += 200) f.window(0.10f, true, t);
    for (int w = 0; w < 5 * (60 + 600 + 60); w++, t += 200) f.window(0.10f, true, t);  // 12 min idle
    CHECK(f.stats().captures == 3);  // boot + after 60 s + 10 min later
  });

  test("adaptive floor above 1.0 A: gate capped at 1.0 A and 'calibration required'", [] {
    ctnf::AdaptiveFloor f;
    for (int w = 0; w < ctnf::kBootWindows; w++) f.window(1.30f + 0.05f * (w % 2), true, 200 * w);
    CHECK(f.calibrationRequired(4));
    CHECK(f.floorA(4) == ctnf::kGateMaxA);
    CHECK(ctnf::gateOnCapped(f.floorA(4), 0.2f) == ctnf::kGateMaxA);
    ctnf::NoiseGate g;
    g.setCap(ctnf::kGateMaxA);
    g.configure(f.floorA(4), 0.2f);
    CHECK(g.onA() <= ctnf::kGateMaxA);
    CHECK(!g.apply(1.2f, 0).belowFloor);  // a 1.2 A reading is NOT hidden by the cap
  });

  test("gate never exceeds 1.0 A for any floor / hysteresis", [] {
    for (float fl = 0.0f; fl < 3.0f; fl += 0.05f)
      for (float h = 0.0f; h <= 0.5f; h += 0.1f) {
        ctnf::NoiseGate g;
        g.setCap(ctnf::kGateMaxA);
        g.configure(fminf(fl, ctnf::kGateMaxA), h);
        CHECK(g.onA() <= ctnf::kGateMaxA + 1e-6f);
        CHECK(g.offA() <= ctnf::kGateMaxA + 1e-6f);
      }
  });

  std::printf("\n%d checks, %d failures\n", checks, failures);
  return failures ? 1 : 0;
}
