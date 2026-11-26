// Native host tests for src/anomaly (Run 3 edge-AI module). No Arduino, no hardware.
// Build & run (from this folder):
//   g++ -std=c++14 -O2 -Wall -Wextra -I../../smartcharge_wallbox/src test_anomaly.cpp
//       ../../smartcharge_wallbox/src/anomaly/AnomalyFeatures.cpp
//       ../../smartcharge_wallbox/src/anomaly/AnomalyDetector.cpp
//       ../../smartcharge_wallbox/src/anomaly/AnomalyDataSource.cpp -o t
//   ./t ../../../edge_ai/reports/sim_stream_expected.csv     unit tests + SIM stream vs Python
//   ./t --parity frames.csv out.csv                          parity harness (edge_ai/tests/test_parity.py)
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "anomaly/AnomalyDataSource.h"
#include "anomaly/AnomalyDetector.h"
#include "anomaly/AnomalyModel.h"
#include "anomaly/AnomalyPolicy.h"
#include "anomaly/AnomalySimStream.h"

using namespace anomaly;

static int failures = 0, checks = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) failures++;
  printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}
static bool near(double a, double b, double tol) { return fabs(a - b) <= tol; }

static Frame fr(float v, float i, uint8_t contactor = 1, float h = 5.0f, uint8_t valid = 1) {
  Frame f;
  f.valid = valid;
  f.contactor = contactor;
  f.v = v;
  f.iEv = i;
  f.iHouse = h + i;
  f.s = v * i;
  f.p = f.s * 0.98f;
  return f;
}

// Runs `n` frames from gen(k) through fresh Rules+features; returns OR of flags of the last frame.
template <class G>
static uint16_t lastFlags(int n, G gen, RuleConfig rc = RuleConfig()) {
  FeatureExtractor fx;
  Rules r(rc);
  uint16_t fl = 0;
  for (int k = 0; k < n; k++) {
    const Frame f = gen(k);
    fl = r.step(f, fx.push(f));
  }
  return fl;
}

static void testFeatures() {
  FeatureExtractor fx;
  for (int k = 0; k < 10; k++) fx.push(fr(230, k % 2 ? 12.0f : 10.0f));
  const Features& a = fx.last();
  check(a.ready10 && near(a.stdI10, 1.0, 1e-5) && near(a.rangeI10, 2.0, 1e-5), "features: std/range of 10/12 A alternation = 1 / 2");
  check(near(a.slopeVi10, 0.0, 1e-4), "features: V constant -> V/I slope 0");

  fx.reset();
  for (int k = 0; k < 10; k++) fx.push(fr(230.0f - 0.5f * (10.0f + k), 10.0f + k));
  check(near(fx.last().slopeVi10, -0.5, 1e-3), "features: V = 230 - 0.5 I -> slope -0.5 V/A");
  check(near(fx.last().rstdI10, 0.0, 1e-3) && fx.last().stdI10 > 2.0f, "features: linear ramp -> detrended std ~0, raw std > 2");

  fx.reset();
  for (int k = 0; k < 60; k++) fx.push(fr(230, 10.0f + k / 60.0f));
  check(fx.last().ready60 && near(fx.last().itrend60, 1.0, 1e-3), "features: +1 A/min ramp -> itrend60 = 1.0");

  fx.reset();
  for (int k = 0; k < 4; k++) fx.push(fr(230, 16));
  check(!fx.last().ready10 && !fx.last().underLoad, "features: < 5 frames -> not ready, not scored");
  Frame bad = fr(230, 16);
  bad.valid = 0;
  for (int k = 0; k < 10; k++) fx.push(k % 2 ? bad : fr(230, 16));
  check(fx.last().ready10 && near(fx.last().stdI10, 0.0, 1e-6), "features: invalid frames are skipped");
}

static void testRules() {
  RuleConfig rc;
  check(rc.fluctStdA == model::kRuleFluctStdA && rc.sagSlope == model::kRuleSagSlope && rc.sagVstd == model::kRuleSagVstd &&
            rc.creepA == model::kRuleCreepA,
        "rules: RuleConfig defaults == thresholds the model was evaluated with");
  // current while OFF
  check(lastFlags(3, [](int) { return fr(230, 5, 0); }) & kCurrentWhileOffFlag, "rule CURRENT_WHILE_OFF: 5 A for 3 s, contactor OFF");
  check(!(lastFlags(2, [](int) { return fr(230, 5, 0); }) & kCurrentWhileOffFlag), "rule CURRENT_WHILE_OFF: only 2 s -> no");
  check(!(lastFlags(10, [](int) { return fr(230, 0.5f, 0); }) & kCurrentWhileOffFlag), "rule CURRENT_WHILE_OFF: 0.5 A -> no");
  check(!(lastFlags(10, [](int) { return fr(230, 16, 1); }) & kCurrentWhileOffFlag), "rule CURRENT_WHILE_OFF: contactor ON -> no");
  // implausible
  check(lastFlags(1, [](int) { return fr(290, 0); }) & kImplausibleFlag, "rule IMPLAUSIBLE: 290 V");
  check(lastFlags(1, [](int) { return fr(140, 0); }) & kImplausibleFlag, "rule IMPLAUSIBLE: 140 V");
  check(lastFlags(1, [](int) { return fr(2, 16); }) & kImplausibleFlag, "rule IMPLAUSIBLE: 16 A at ~0 V");
  check(lastFlags(1, [](int) { return fr(NAN, 16); }) & kImplausibleFlag, "rule IMPLAUSIBLE: NaN voltage in a valid frame");
  check(lastFlags(1, [](int) { Frame f = fr(230, 16); f.saturated = 1; return f; }) & kImplausibleFlag, "rule IMPLAUSIBLE: ADC saturated");
  check(!(lastFlags(30, [](int k) { return fr(225.0f + 0.01f * k, 16.0f + 0.001f * k); }) & kImplausibleFlag), "rule IMPLAUSIBLE: 225 V / 16 A -> no");
  // dropout / stale
  check(lastFlags(2, [](int) { return fr(230, 16, 1, 5, 0); }) & kDropoutStaleFlag, "rule DROPOUT_STALE: 2 missing frames");
  check(!(lastFlags(1, [](int) { return fr(230, 16, 1, 5, 0); }) & kDropoutStaleFlag), "rule DROPOUT_STALE: 1 missing frame -> no");
  check(lastFlags(3, [](int) { return fr(230, 16); }) & kDropoutStaleFlag, "rule DROPOUT_STALE: 3 identical frames (frozen)");
  check(!(lastFlags(30, [](int k) { return fr(230.0f + 0.01f * k, 16); }) & kDropoutStaleFlag), "rule DROPOUT_STALE: changing values -> no");
  // over limit
  check(lastFlags(5, [](int) { return fr(225, 16, 1, 26); }) & kOverLimitFlag, "rule OVER_LIMIT: 42 A house main for 5 s");
  check(!(lastFlags(4, [](int) { return fr(225, 16, 1, 26); }) & kOverLimitFlag), "rule OVER_LIMIT: 4 s -> no");
  check(!(lastFlags(60, [](int k) { return fr(225.0f + 0.01f * k, 16, 1, 20); }) & kOverLimitFlag), "rule OVER_LIMIT: 36 A -> no");
  // absolute overcurrent + creep rule
  check(lastFlags(2, [](int k) { return fr(225.0f + 0.01f * k, 22.5f); }) & kAbsOvercurrentFlag, "rule ABS_OVERCURRENT: 22.5 A for 2 s");
  check(lastFlags(5, [](int k) { return fr(225.0f + 0.01f * k, 21.3f); }) & kCreepRuleFlag, "rule CREEP: 21.3 A for 5 s");
  check(!(lastFlags(60, [](int k) { return fr(225.0f + 0.01f * k, 20.0f); }) & (kCreepRuleFlag | kAbsOvercurrentFlag)), "rule CREEP: 20 A -> no");
  // fluctuation (after warm-up)
  check(lastFlags(30, [](int k) { return fr(225.0f + 0.01f * k, k % 4 < 2 ? 16.0f : 8.0f); }) & kFluctRuleFlag, "rule FLUCT: 16/8 A cycling");
  check(!(lastFlags(8, [](int k) { return fr(225.0f + 0.01f * k, k % 4 < 2 ? 16.0f : 8.0f); }) & kFluctRuleFlag), "rule FLUCT: inside 12 s warm-up -> no");
  check(!(lastFlags(60, [](int k) { return fr(225.0f + 0.01f * k, 16.0f + 0.05f * (k % 2)); }) & kFluctRuleFlag), "rule FLUCT: steady 16 A -> no");
  // sag
  check(lastFlags(30, [](int k) { const float i = k % 4 < 2 ? 16.0f : 12.0f; return fr(232.0f - 1.0f * i, i); }) & kSagRuleFlag,
        "rule SAG: V drops 1 V/A with current");
  check(lastFlags(30, [](int k) { return fr(225.0f + (k % 3 == 0 ? -6.0f : 0.0f), 16.0f + 0.001f * k); }) & kSagRuleFlag,
        "rule SAG: voltage dips under load (vstd, 6 V dips)");
  // Run 4: normal Egyptian feeder variation (3 V dips every 3 s, V std ~1.4 V) is below the 2.0 V threshold.
  check(!(lastFlags(30, [](int k) { return fr(205.0f + (k % 3 == 0 ? -3.0f : 0.0f), 16.0f + 0.001f * k); }) & kSagRuleFlag),
        "rule SAG: Egyptian evening variation at 205 V (std ~1.4 V) -> no");
  // Run 4 EV-only (REAL, no house CT): house value is NaN.
  {
    RuleConfig ev; ev.houseRules = false;
    check(lastFlags(3, [](int) { Frame f = fr(230, 16); f.iHouse = NAN; return f; }, ev) & kDropoutStaleFlag,
          "rule DROPOUT_STALE (EV-only): 3 identical frames with NaN house -> frozen");
    check(lastFlags(3, [](int) { Frame f = fr(230, 16); f.iHouse = NAN; return f; }) & kDropoutStaleFlag,
          "rule DROPOUT_STALE: NaN house values compare equal (frozen stream still detected)");
    check(!(lastFlags(10, [](int) { return fr(225, 16, 1, 30); }, ev) & kOverLimitFlag),
          "rule OVER_LIMIT (EV-only): disabled even with a 46 A house value (SIM-only class)");
  }
  check(!(lastFlags(60, [](int k) { const float i = k % 4 < 2 ? 16.0f : 14.0f; return fr(232.0f - 0.09f * i + 0.001f * k, i); }) & kSagRuleFlag),
        "rule SAG: normal 0.09 ohm supply -> no");
}

static void testPolicy() {
  Policy def;
  check(!def.config().autoPause, "policy: auto-pause is OFF by default");
  bool anyPause = false, warned = false;
  for (int k = 0; k < 200; k++) {
    const PolicyOutput o = def.step(true, Source::Real);
    anyPause |= o.pauseRequest;
    if (k == 3) check(!o.warn, "policy: no warning after 4 anomalous frames");
    if (k == 4) warned = o.warn && o.newWarning;
  }
  check(warned, "policy: warning at the 5th consecutive anomalous frame");
  check(!anyPause, "policy: default config never requests a pause (200 anomalous frames)");

  PolicyConfig on;
  on.autoPause = true;
  Policy sim(on);
  int simReq = 0, simSup = 0;
  for (int k = 0; k < 200; k++) {
    const PolicyOutput o = sim.step(true, Source::Sim);
    simReq += o.pauseRequest;
    simSup += o.pauseSuppressedSim;
  }
  check(simReq == 0 && simSup == 1, "policy: auto-pause ON + SIM source -> never a pause request (suppressed once)");

  Policy real(on);
  int req = 0, at = -1;
  for (int k = 0; k < 200; k++) {
    const PolicyOutput o = real.step(true, Source::Real);
    if (o.pauseRequest) { req++; if (at < 0) at = k; }
  }
  check(req == 1 && at == on.pauseAfterM - 1, "policy: auto-pause ON + REAL -> exactly one request, at frame M");
  real.step(false, Source::Real);
  int again = 0;
  for (int k = 0; k < 40; k++) again += real.step(true, Source::Real).pauseRequest;
  check(again == 1, "policy: a new anomalous run after a normal frame may request again");
  int brief = 0;
  Policy real2(on);
  for (int k = 0; k < 400; k++) brief += real2.step(k % 20 != 0, Source::Real).pauseRequest;
  check(brief == 0, "policy: runs shorter than M never request a pause");
}

// ---- CSV helpers ----
static std::vector<std::string> split(const std::string& s) {
  std::vector<std::string> out;
  std::string cur;
  std::stringstream ss(s);
  while (std::getline(ss, cur, ',')) out.push_back(cur);
  if (!s.empty() && s.back() == ',') out.push_back("");
  return out;
}
static float num(const std::string& s) { return s.empty() || s == "nan" || s == "NaN" ? NAN : strtof(s.c_str(), nullptr); }

static void testSimStream(const char* expectedCsv) {
  std::ifstream in(expectedCsv);
  if (!in) {
    check(false, "SIM stream: expected CSV not found (run edge_ai/training/export_c.py)");
    return;
  }
  std::string line;
  std::getline(in, line);
  const auto hdr = split(line);
  auto col = [&](const char* n) { for (size_t k = 0; k < hdr.size(); k++) if (hdr[k] == n) return (int)k; return -1; };
  const int cScore = col("score"), cCls = col("cls"), cFlags = col("flags"), cAnom = col("anomalous");
  SimDataSource src;
  Detector det;
  Policy pol;
  uint32_t n = 0, clsOk = 0, flagsOk = 0, anomOk = 0, warnings = 0;
  double maxScoreErr = 0;
  while (std::getline(in, line) && n < sim::kFrames) {
    const auto c = split(line);
    Frame f;
    src.next(f);
    if (src.clipStart()) { det.reset(); pol.reset(); }
    const Result& r = det.push(f);
    warnings += pol.step(r.anomalous, src.kind()).newWarning;
    const double es = num(c[cScore]);
    maxScoreErr = fmax(maxScoreErr, fabs(es - r.score) / fmax(1.0, fabs(es)));
    clsOk += (int)num(c[cCls]) == r.cls;
    flagsOk += (int)num(c[cFlags]) == r.flags;
    anomOk += (int)num(c[cAnom]) == r.anomalous;
    n++;
  }
  printf("      SIM stream: %u frames, flags %u, class %u, anomalous %u identical; max rel score err %.2e; warnings %u\n", n,
         flagsOk, clsOk, anomOk, maxScoreErr, warnings);
  check(n == sim::kFrames, "SIM stream: every flash frame compared with the Python detector");
  check(flagsOk == n && anomOk == n, "SIM stream: rule flags and anomalous decision identical to Python");
  check(clsOk >= n - n / 1000, "SIM stream: final class identical to Python (>= 99.9 %)");
  check(maxScoreErr < 1e-3, "SIM stream: ML score within 1e-3 relative of Python");
  check(warnings >= 7, "SIM stream: at least one warning per anomaly clip (7 clips)");
}

static int parity(const char* inPath, const char* outPath) {
  std::ifstream in(inPath);
  FILE* out = fopen(outPath, "w");
  if (!in || !out) return 2;
  std::string line;
  std::getline(in, line);
  const auto hdr = split(line);
  auto col = [&](const char* n) { for (size_t k = 0; k < hdr.size(); k++) if (hdr[k] == n) return (int)k; return -1; };
  const int cs = col("session_id"), cv = col("valid"), cc = col("contactor"), cV = col("v"), cI = col("i_ev"), cH = col("i_house"),
            cP = col("p"), cS = col("s"), cSat = col("saturated");
  fprintf(out, "std_i10,range_i10,rstd_i10,vstd10,slope_vi10,itrend60,pf,ready10,ready60,under_load,flags,score,ml_anom,ml_class,cls,anomalous,load_age\n");
  Detector det;
  std::string prev;
  while (std::getline(in, line)) {
    const auto c = split(line);
    if (c[cs] != prev) { det.reset(); prev = c[cs]; }
    Frame f;
    f.valid = (uint8_t)num(c[cv]);
    f.contactor = (uint8_t)num(c[cc]);
    f.saturated = (uint8_t)num(c[cSat]);
    f.v = num(c[cV]); f.iEv = num(c[cI]); f.iHouse = num(c[cH]); f.p = num(c[cP]); f.s = num(c[cS]);
    const Result& r = det.push(f);
    fprintf(out, "%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%d,%d,%d,%.7g,%d,%d,%d,%d,%d\n", r.f.stdI10, r.f.rangeI10, r.f.rstdI10,
            r.f.vstd10, r.f.slopeVi10, r.f.itrend60, r.f.pf, r.f.ready10, r.f.ready60, r.f.underLoad, r.flags, r.score,
            r.mlAnomalous, r.mlClass, r.cls, r.anomalous, r.loadAge);
  }
  fclose(out);
  return 0;
}

int main(int argc, char** argv) {
  if (argc == 4 && !strcmp(argv[1], "--parity")) return parity(argv[2], argv[3]);
  testFeatures();
  testRules();
  testPolicy();
  if (argc > 1) testSimStream(argv[1]);
  printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
