// Host tests (fw 1.7.1): no false voltage without mains.
// Synthesized GPIO35 windows (pin mV around the ~1765 mV bias) run through the REAL
// PowerCalculator and the mains-presence rule (metering/ChannelValidity.h), then the
// grid debounce (core/GridPresence.h) + relay policy (core/RelayLogic.h) + coil
// interlock (core/CoilInterlock.h).
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>

#include "core/CoilInterlock.h"
#include "core/GridPresence.h"
#include "core/RelayLogic.h"
#include "metering/ChannelValidity.h"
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
constexpr float FACTOR = 840.2f;  // reference calibration on the device (V per V at the pin)
constexpr float BIAS_MV = 1765.0f;
constexpr double PI = 3.14159265358979;
static float gv[N], gi[N];
static uint32_t gt[N];

struct Win {
  chv::State st;
  chv::MainsReason why;
  float vrms, shownV;
  PowerCalculator::Result r;
};

// pin(t) in mV -> volts (pin V x factor, DC included as on the device) -> classify.
template <typename F>
static Win run(F pinMv) {
  float mn = 1e9f, mx = -1e9f;
  double sum = 0;
  for (int k = 0; k < N; k++) {
    gt[k] = k * TS;
    const float mv = pinMv(gt[k] * 1e-6);
    mn = std::fmin(mn, mv);
    mx = std::fmax(mx, mv);
    sum += mv;
    gv[k] = mv / 1000.0f * FACTOR;
    gi[k] = 0;
  }
  const chv::Raw raw = (mx - mn) < 3.0f ? chv::Raw::Flat : chv::Raw::Ok;  // AdcChannel flat rule
  const auto r = PowerCalculator::compute(gv, gi, gt, N);
  chv::Limits L;
  chv::MainsReason why = chv::MainsReason::BelowThreshold;
  const chv::State st =
      chv::classifyVoltageMains(raw, (float)(sum / N), r.vrms, r.vpeak, r.freqHz, r.zeroCrossings, 100.0f, L, &why,
                                r.rawZeroCrossings);
  // What the engine reports: OK -> vrms; NO_AC -> 0 V (never the scaled noise)
  const float shown = st == chv::State::Ok ? r.vrms : (st == chv::State::NoAc ? 0.0f : NAN);
  return {st, why, r.vrms, shown, r};
}

static float sine(double t, float rmsMv, float hz) { return rmsMv * 1.41421356f * (float)std::sin(2 * PI * hz * t); }

int main() {
  std::mt19937 rng(42);

  test("bias only (flat 1765 mV): No AC, 0 V", [] {
    const Win w = run([](double) { return BIAS_MV; });
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.shownV == 0.0f);
  });

  test("bias + 1 mV dither: No AC, 0 V", [] {
    std::mt19937 r(1);
    std::normal_distribution<float> n(0, 1.0f);
    const Win w = run([&](double) { return BIAS_MV + n(r); });
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.shownV == 0.0f);
  });

  test("bias + broadband noise 97 mV RMS (= 82 V scaled, measured 2026-11-28): No AC, 0 V", [] {
    std::mt19937 r(2);
    std::normal_distribution<float> n(0, 97.0f);
    const Win w = run([&](double) { return BIAS_MV + n(r); });
    CHECK(w.vrms > 75.0f && w.vrms < 90.0f);  // the old firmware's raw value
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.shownV == 0.0f);
  });

  test("bias + broadband noise 146 mV RMS (= 123 V scaled, shown as ~120 V before the fix): No AC, 0 V", [] {
    std::mt19937 r(3);
    std::normal_distribution<float> n(0, 146.0f);
    const Win w = run([&](double) { return BIAS_MV + n(r); });
    CHECK(w.vrms > 110.0f);
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.shownV == 0.0f);
  });

  test("bias + very strong noise 250 mV RMS (= 210 V scaled): No AC (no 50 Hz / not sine)", [] {
    std::mt19937 r(4);
    std::normal_distribution<float> n(0, 250.0f);
    const Win w = run([&](double) { return BIAS_MV + n(r); });
    CHECK(w.vrms > 150.0f);
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.why == chv::MainsReason::No50Hz || w.why == chv::MainsReason::NotSine);
    CHECK(w.shownV == 0.0f);
  });

  test("bias + 100 Hz adapter ripple 300 mV RMS (= 252 V scaled): No AC", [] {
    const Win w = run([](double t) { return BIAS_MV + sine(t, 300, 100); });
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.why == chv::MainsReason::No50Hz);
  });

  test("bias + 1 kHz switching ripple 300 mV RMS: No AC", [] {
    const Win w = run([](double t) { return BIAS_MV + sine(t, 300, 1000); });
    CHECK(w.st == chv::State::NoAc);
  });

  test("bias + 50 Hz ground-loop pickup 143 mV RMS (= 120 V scaled): No AC (below 150 V, cannot be mains)", [] {
    const Win w = run([](double t) { return BIAS_MV + sine(t, 143, 50); });
    CHECK(w.vrms > 115.0f && w.vrms < 125.0f);
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.why == chv::MainsReason::BelowThreshold);
  });

  test("bias + 50 Hz square wave at 250 V scaled (crest 1.0): No AC (not sine)", [] {
    const Win w = run([](double t) { return BIAS_MV + (std::sin(2 * PI * 50 * t) >= 0 ? 297.5f : -297.5f); });
    CHECK(w.st == chv::State::NoAc);
    CHECK(w.why == chv::MainsReason::NotSine);
  });

  test("real 230 V 50 Hz sine: OK, 230 V within 1 %", [] {
    const float pin = 230.0f / FACTOR * 1000.0f;  // 273.7 mV RMS
    const Win w = run([&](double t) { return BIAS_MV + sine(t, pin, 50); });
    CHECK(w.st == chv::State::Ok);
    CHECK(w.why == chv::MainsReason::Ok);
    CHECK(std::fabs(w.shownV - 230.0f) < 2.3f);
    CHECK(std::fabs(w.r.freqHz - 50.0f) < 0.2f);
  });

  test("real 230 V sine + the measured 24 mV noise: still OK, within 1 %", [] {
    std::mt19937 r(5);
    std::normal_distribution<float> n(0, 24.0f);
    const float pin = 230.0f / FACTOR * 1000.0f;
    const Win w = run([&](double t) { return BIAS_MV + sine(t, pin, 50) + n(r); });
    CHECK(w.st == chv::State::Ok);
    CHECK(std::fabs(w.shownV - std::sqrt(230.0f * 230.0f + (24.0f * FACTOR / 1000) * (24.0f * FACTOR / 1000))) < 2.5f);
  });

  test("real 200 V and 250 V at 49.8 / 50.2 Hz: OK", [] {
    for (float v : {200.0f, 250.0f})
      for (float hz : {49.8f, 50.2f}) {
        const float pin = v / FACTOR * 1000.0f;
        const Win w = run([&](double t) { return BIAS_MV + sine(t, pin, hz); });
        CHECK(w.st == chv::State::Ok);
        CHECK(std::fabs(w.shownV - v) < v * 0.01f);
      }
  });

  test("clean 230 V sine at 45 Hz: FREQ_OUT_OF_RANGE (abnormal supply, not hidden as No AC)", [] {
    const float pin = 230.0f / FACTOR * 1000.0f;
    const Win w = run([&](double t) { return BIAS_MV + sine(t, pin, 45); });
    CHECK(w.st == chv::State::FreqOut);
  });

  test("no power without mains: NO_AC window -> 0 W even with a (noise) current", [] {
    CHECK(chv::windowPowerW(chv::State::NoAc, chv::State::Ok, 9.3f, 870.0f) == 0.0f);
    CHECK(chv::windowPowerW(chv::State::Ok, chv::State::NoLoad, 0.0f, 12.0f) == 0.0f);
    CHECK(chv::windowPowerW(chv::State::Ok, chv::State::Ok, 9.0f, 2070.0f) == 2070.0f);
    CHECK(std::isnan(chv::windowPowerW(chv::State::MidpointOut, chv::State::Ok, 9.0f, 2070.0f)));
    EnergyMeter e;
    for (int k = 0; k < 18000; k++) e.add(chv::windowPowerW(chv::State::NoAc, chv::State::Ok, 9.3f, 870.0f), 200);  // 1 h
    CHECK(e.wh() == 0.0);
  });

  test("mains loss during a session: 2 No-AC windows -> grid lost -> relay logic OFF", [] {
    GridPresence g(true);
    RelayLogic relay(30000);
    relay.boot(0);
    CHECK(relay.requestOn(40000) == RelayRefusal::None);
    CHECK(g.update(false) == GridEvent::None);  // one noisy window is not enough
    CHECK(g.update(true) == GridEvent::None);
    CHECK(g.update(false) == GridEvent::None);
    const GridEvent e = g.update(false);       // 2 net windows without mains (~0.5 s)
    CHECK(e == GridEvent::Lost);
    if (e == GridEvent::Lost) relay.requestOff(41000, "grid loss");  // what the controller does
    CHECK(!relay.isOn());
    CHECK(!g.present());
  });

  test("mains back: Restored after 2 mains windows, but the relay stays OFF (no auto-restart)", [] {
    GridPresence g(false);
    RelayLogic relay(30000);
    relay.boot(0);
    CHECK(g.update(true) == GridEvent::None);
    CHECK(g.update(true) == GridEvent::Restored);
    CHECK(!relay.isOn());
  });

  test("relay never ON without valid mains: the coil interlock refuses the turn-on", [] {
    CoilLimits l;
    l.heartbeatMs = 2000;
    l.measurementStaleMs = 2000;
    CoilInterlock lock(l);
    CoilInputs in;
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 50000;
    in.hwEnabled = true;
    in.logicOn = true;
    in.haveWindow = true;
    in.gridPresent = false;  // No AC
    CHECK(lock.evaluate(in) == CoilBlock::NoGrid);
    CHECK(!lock.outputOn());
  });

  test("noisy windows never flip the grid to present", [] {
    GridPresence g(false);
    std::mt19937 r(6);
    std::normal_distribution<float> n(0, 146.0f);
    for (int k = 0; k < 50; k++) {
      const Win w = run([&](double) { return BIAS_MV + n(r); });
      CHECK(g.update(w.st == chv::State::Ok) == GridEvent::None);
    }
    CHECK(!g.present());
  });

  std::printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
