// Host test (2026-11-17): welded-contactor detection (current while the
// contactor is commanded OPEN).  g++ -std=c++14 -I../../smartcharge_wallbox/src ...
#include <cmath>
#include <cstdio>
#include <cstring>

#include "config.h"
#include "core/WeldedDetector.h"
#include "types.h"

static int fails = 0, checks = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) fails++;
  std::printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

// Feed a constant current every 500 ms for `ms`; return whether it was raised at the end.
static bool feed(WeldedDetector& d, uint32_t& t, uint32_t ms, bool closed, bool valid, float a) {
  bool on = false;
  for (uint32_t e = 0; e < ms; e += 500) { t += 500; on = d.update(t, closed, valid, a, d.threshold()); }
  return on;
}

int main() {
  const float thr = WeldedDetector::effectiveThreshold(cfg::kWeldedCurrentA, 1.0f);
  check(thr == cfg::kWeldedCurrentA, "threshold = configured 4.0 A with the 1.0 A cut-off");
  check(WeldedDetector::effectiveThreshold(cfg::kWeldedCurrentA, 2.25f) == 4.5f, "threshold never below 2x cut-off (2.25 A -> 4.5 A)");
  check(cfg::kWeldedCurrentA > 3.68f, "threshold above every idle reading observed (raw max 3.68 A)");
  check(cfg::kWeldedRaiseMs > 2500, "persistence longer than the longest idle burst (~2.5 s)");

  {  // real weld: 10 A with the contactor open → raised after settle + raise time
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    check(!feed(d, t, cfg::kWeldedSettleMs, false, true, 10.0f), "no decision during the settle time after opening");
    check(!feed(d, t, cfg::kWeldedRaiseMs - 1000, false, true, 10.0f), "10 A open: not yet raised before the raise time");
    check(feed(d, t, 1500, false, true, 10.0f), "10 A open for > raise time: WELDED raised");
  }
  {  // contactor closed on purpose: 16 A is normal
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    check(!feed(d, t, 60000, true, true, 16.0f), "16 A with the contactor commanded CLOSED never raises");
  }
  {  // idle noise pattern from the battery soak: isolated 1-3.2 A pairs
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    bool any = false;
    for (int k = 0; k < 120; k++) {
      any |= feed(d, t, 2500, false, true, (k % 7 == 0) ? 3.21f : 0.0f);
      any |= feed(d, t, 2500, false, true, 0.0f);
    }
    check(!any, "observed idle noise (isolated readings up to 3.21 A) never raises");
  }
  {  // sustained 3.5 A (below threshold) does not raise
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    check(!feed(d, t, 60000, false, true, 3.5f), "3.5 A sustained (below 4.0 A) never raises");
  }
  {  // a dip below the threshold restarts the timer
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    feed(d, t, cfg::kWeldedSettleMs, false, true, 0.0f);
    bool on = false;
    for (int k = 0; k < 20; k++) {
      on |= feed(d, t, cfg::kWeldedRaiseMs - 1000, false, true, 8.0f);
      on |= feed(d, t, 500, false, true, 0.0f);
    }
    check(!on, "8 A interrupted before the raise time every cycle never raises");
  }
  {  // invalid current channel: cannot judge
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    check(!feed(d, t, 60000, false, false, 10.0f), "invalid current channel never raises");
    check(!feed(d, t, 60000, false, true, NAN), "NaN current never raises");
  }
  {  // closing the contactor resets; opening again needs settle + raise again
    WeldedDetector d(thr, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs);
    uint32_t t = 1000;
    feed(d, t, cfg::kWeldedSettleMs + cfg::kWeldedRaiseMs - 1000, false, true, 10.0f);
    feed(d, t, 1000, true, true, 10.0f);
    check(!feed(d, t, cfg::kWeldedSettleMs, false, true, 10.0f), "after re-opening: settle time applies again");
  }
  // wire contract with the app / backend
  check(std::strcmp(wire(F_CONTACTOR_WELDED), "CONTACTOR_WELDED") == 0, "wire name CONTACTOR_WELDED");
  check(faultFromWire("CONTACTOR_WELDED") == F_CONTACTOR_WELDED, "CONTACTOR_WELDED parses back");
  check((kNonBlockingFaults & F_CONTACTOR_WELDED) == 0, "CONTACTOR_WELDED is a blocking fault");
  check((kLatchedFaults & F_CONTACTOR_WELDED) != 0, "CONTACTOR_WELDED is latched (CLEAR_FAULTS after the cause is gone)");
  bool listed = false;
  for (uint16_t f : kAllFaults) listed |= f == F_CONTACTOR_WELDED;
  check(listed, "CONTACTOR_WELDED is in kAllFaults (reported in telemetry)");

  std::printf("\n%d checks, %d failure(s)\n", checks, fails);
  return fails ? 1 : 0;
}
