// Host test (2026-11-17): per-channel measurement validity — findings F1, F3,
// F4, F5, F6 and the calibration guards.
//   g++ -std=c++14 -I../../smartcharge_wallbox/src test_channel_validity.cpp -o t && ./t
#include <cmath>
#include <cstdio>
#include <cstring>

#include "config.h"
#include "metering/ChannelValidity.h"

using namespace chv;

static int fails = 0, checks = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) fails++;
  std::printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

int main() {
  const Limits L;  // same values as config.h (asserted in test_ct_config / below)
  const float noAc = 100.0f;

  // ── F1: one sensor disconnected keeps the other value ──
  {
    const State v = classifyVoltage(Raw::Ok, 1770, 228.0f, 50.0f, noAc, L);
    const State i = classifyCurrentRaw(Raw::Flat, 3200, L);  // CT input stuck at the 3.3 V rail
    check(v == State::Ok && valid(v), "F1: voltage OK while the current channel is flat at a rail");
    check(i == State::FlatAtRail && !valid(i), "F1: current FLAT_AT_RAIL is invalid");
    const Derived d = derive(v, i);
    check(!d.powerValid && d.anyInvalid, "F1: power / PF / energy NOT computed with one channel invalid");
    const State v2 = classifyVoltage(Raw::Clipping, 1770, 300.0f, 50.0f, noAc, L);
    const State i2 = classifyCurrentRaw(Raw::Ok, 1660, L);
    check(!valid(v2) && valid(i2), "F1: current stays valid while the voltage channel clips");
    check(!derive(v2, i2).powerValid, "F1: ... and power is not computed");
    check(derive(State::Ok, State::NoLoad).powerValid, "both valid (OK + NO_LOAD) -> power computed (0 W)");
    check(derive(State::NoAc, State::NoLoad).powerValid, "NO_AC + NO_LOAD are valid states");
  }

  // ── F3: no-AC threshold ──
  {
    // 15 mV pin noise x 869.1 = 13 V; with mains OFF on 2026-11-17: 61 mV x 869.1 = 53 V.
    check(classifyVoltage(Raw::Ok, 1770, 0.015f * 869.1f, NAN, noAc, L) == State::NoAc, "F3: 13 V of pin noise -> NO_AC");
    check(classifyVoltage(Raw::Ok, 1775, 0.061f * 869.1f, NAN, noAc, L) == State::NoAc, "F3: 53 V ghost (mains off) -> NO_AC");
    check(valid(State::NoAc), "F3: NO_AC is a valid reading (no supply), not a sensor fault");
    check(classifyVoltage(Raw::Ok, 1770, 120.0f, 50.0f, noAc, L) == State::Ok, "120 V (above no-AC, below grid) -> OK value");
    check(classifyVoltage(Raw::Ok, 1770, 228.0f, 50.0f, noAc, L) == State::Ok, "228 V 50 Hz -> OK");
    check(classifyVoltage(Raw::Ok, 1770, 228.0f, 55.0f, noAc, L) == State::FreqOut, "228 V at 55 Hz -> FREQ_OUT_OF_RANGE (voltage only)");
    check(classifyVoltage(Raw::Ok, 1770, 120.0f, NAN, noAc, L) == State::Ok, "frequency only judged with grid present");
    check(classifyVoltage(Raw::Ok, 1770, 228.0f, 50.0f, 0.0f, L) == State::Ok, "no-AC threshold 0 disables it");
  }

  // ── F5: flat voltage — no grid only when the mean is in range ──
  {
    check(classifyVoltage(Raw::Flat, 1720, 0.0f, NAN, noAc, L) == State::NoAc, "F5: flat at the 1.72 V bias -> NO_AC (no grid)");
    check(classifyVoltage(Raw::Flat, 142, 0.0f, NAN, noAc, L) == State::FlatAtRail, "F5: flat at the 0 V rail (142 mV floor) -> FLAT_AT_RAIL");
    check(classifyVoltage(Raw::Flat, 3140, 0.0f, NAN, noAc, L) == State::FlatAtRail, "F5: flat at the 3.3 V rail -> FLAT_AT_RAIL");
    check(classifyVoltage(Raw::Flat, 1000, 0.0f, NAN, noAc, L) == State::MidpointOut, "flat at 1.0 V -> MIDPOINT_OUT_OF_RANGE");
    check(!valid(State::FlatAtRail), "F5: FLAT_AT_RAIL is invalid (sensor fault path)");
    check(std::strcmp(wire(State::FlatAtRail), "FLAT_AT_RAIL") == 0 && std::strcmp(wire(State::NoAc), "NO_AC") == 0 &&
              std::strcmp(wire(State::NoLoad), "NO_LOAD") == 0 && std::strcmp(wire(State::MidpointOut), "MIDPOINT_OUT_OF_RANGE") == 0,
          "wire names");
  }

  // ── Current channel ──
  {
    check(classifyCurrentRaw(Raw::Flat, 1660, L) == State::FlatSignal, "flat current at the bias stays invalid (unchanged)");
    check(classifyCurrentRaw(Raw::MidpointOut, 600, L) == State::MidpointOut, "current midpoint out -> invalid");
    check(finishCurrent(State::Ok, 0.0f) == State::NoLoad, "F4: below the noise cut-off (filtered 0 A) -> NO_LOAD");
    check(finishCurrent(State::Ok, 16.2f) == State::Ok, "16.2 A -> OK");
    check(finishCurrent(State::Clipping, 0.0f) == State::Clipping, "invalid stays invalid (never a valid zero)");
    check(classifyCurrentRaw(Raw::Error, 1660, L) == State::Error && !valid(State::Error), "simulated sensor error -> SENSOR_ERROR");
  }

  // ── F6: per-channel fault flags are reachable (debounced) ──
  {
    Debounce v, i;
    for (int k = 0; k < 7; k++) { v.update(false, 8); i.update(true, 8); }
    check(!v.fault, "F6: 7 invalid windows -> no fault yet");
    v.update(false, 8);
    check(v.fault && !i.fault, "F6: 8th invalid window raises the VOLTAGE fault only");
    for (int k = 0; k < 7; k++) v.update(true, 8);
    check(v.fault, "F6: fault held for 7 valid windows");
    v.update(true, 8);
    check(!v.fault, "F6: cleared after 8 valid windows");
    Debounce x;
    for (int k = 0; k < 20; k++) x.update(k % 2 == 0, 8);
    check(!x.fault, "alternating windows never latch a fault (debounce)");
  }

  // ── Thresholds from a measured noise floor ──
  {
    check(std::fabs(suggestThreshold(4.0f, 100.0f) - 1.2f) < 1e-4f, "4 mV rms x 100 A/V x 3 = 1.2 A");
    check(std::fabs(suggestThreshold(15.0f, 869.1f) - 39.1095f) < 1e-3f, "15 mV x 869.1 x 3 = 39.1 V");
    check(std::isnan(suggestThreshold(NAN, 100.0f)) && std::isnan(suggestThreshold(4.0f, 0.0f)), "no suggestion without data");
    // 1 A = 10 mV RMS at 100 A/V (accuracy limit near the noise floor)
    check(std::fabs(1.0f / 100.0f * 1000.0f - 10.0f) < 1e-4f, "1 A = 10 mV RMS at 100 A/V");
  }

  // ── Calibration guards (user checkpoint: min > 150 mV, max < 3100 mV, mean 1400-1950 mV) ──
  {
    check(calibrationGuard(1394, 2144, 1769, 260, 100, L) == CalRefusal::None, "ZMPT with mains (2026-10-19 log) -> accepted");
    check(calibrationGuard(140, 2144, 1769, 260, 100, L) == CalRefusal::Clipping, "min <= 150 mV -> refused CLIPPING");
    check(calibrationGuard(1394, 3105, 1769, 260, 100, L) == CalRefusal::Clipping, "max >= 3100 mV -> refused CLIPPING");
    check(calibrationGuard(1000, 2000, 1300, 260, 100, L) == CalRefusal::MidpointOut, "mean 1300 mV -> refused MIDPOINT");
    check(calibrationGuard(1646, 1899, 1775, 61, 100, L) == CalRefusal::TooSmall, "mains OFF (61 mV noise) -> refused SIGNAL_TOO_SMALL");
    check(calibrationGuard(1700, 1700, 1700, 0, 100, L) == CalRefusal::FlatOrNoSignal, "flat -> refused NO_SIGNAL");
    check(calibrationGuard(NAN, NAN, NAN, NAN, 100, L) == CalRefusal::Starting, "no window -> refused");
    check(calibrationGuard(1500, 1820, 1660, 30, 20, L) == CalRefusal::None, "CT with ~3 A load -> accepted");
  }

  // ── Defaults match config.h and stay safe ──
  {
    check(L.clipLowMv == cfg::kAdcClipLowMv && L.clipHighMv == cfg::kAdcClipHighMv && L.midLowMv == cfg::kAdcMidLowMv &&
              L.midHighMv == cfg::kAdcMidHighMv && L.gridPresentV == cfg::kGridPresentVrms && L.fMinHz == cfg::kFreqMinHz &&
              L.fMaxHz == cfg::kFreqMaxHz,
          "Limits defaults == config.h");
    check(cfg::kNoAcDefaultV < cfg::kGridPresentVrms && cfg::kNoAcMaxV < cfg::kGridPresentVrms,
          "no-AC threshold (default and max) below the grid-present threshold -> never changes a charging decision");
    check(cfg::kCtPersistA < cfg::kNoLoadCurrentA, "current cut-off default below the no-load threshold");
    check(cfg::kCurrentCutoffMaxA < cfg::kMinCurrentLimitA, "max configurable cut-off below the 6 A minimum charging current");
  }

  std::printf("\n%d checks, %d failure(s)\n", checks, fails);
  return fails ? 1 : 0;
}
