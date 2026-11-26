// Host tests: house load management rules (core/LoadManager.h).
// Build & run:  g++ -std=c++17 -Wall -Wextra -I../../smartcharge_wallbox/src test_load_manager.cpp -o t && ./t
#include <cstdio>

#include "core/LoadManager.h"

static int checks = 0, failures = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) failures++;
  printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

// Feed `n` windows of `a` amps (valid), 250 ms apart. Returns the new time.
static uint32_t feed(LoadManager& lm, uint32_t t, int n, float a, bool valid = true) {
  for (int i = 0; i < n; i++) { lm.update(valid, a, t); t += 250; }
  return t;
}

// Bring a manager to OK (limit 40 → resume below 20 A).
static uint32_t toOk(LoadManager& lm, uint32_t t) { return feed(lm, t, 245, 10.0f); }  // 61 s

int main() {
  {
    LoadManager lm;
    check(lm.state() == LmState::Unavailable && !lm.chargingAllowed(), "boot: UNAVAILABLE, charging not allowed");
    uint32_t t = feed(lm, 0, 200, 10.0f);  // 50 s below threshold
    check(lm.state() == LmState::Unavailable, "UNAVAILABLE -> needs 60 s sustained low (50 s not enough)");
    t = feed(lm, t, 50, 10.0f);
    check(lm.state() == LmState::Ok, "UNAVAILABLE -> OK after 60 s below limit-16-4");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    t = feed(lm, t, 4, 45.0f);
    check(lm.state() == LmState::Ok, "4 windows over limit: still OK");
    t = feed(lm, t, 1, 45.0f);
    check(lm.state() == LmState::Paused, "5th consecutive window over limit: PAUSED");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    t = feed(lm, t, 4, 45.0f);
    t = feed(lm, t, 1, 39.0f);
    t = feed(lm, t, 4, 45.0f);
    check(lm.state() == LmState::Ok, "over-limit run broken by a valid low window: no pause");
    t = feed(lm, t, 2, 0, false);  // invalid windows in between
    t = feed(lm, t, 1, 45.0f);
    check(lm.state() == LmState::Paused, "invalid windows neither count nor reset the over-limit run");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    t = feed(lm, t, 5, 45.0f);
    check(lm.state() == LmState::Paused, "setup: paused");
    t = feed(lm, t, 400, 25.0f);  // between resume (20 A) and limit (40 A): 100 s
    check(lm.state() == LmState::Paused, "hysteresis: 25 A (below limit, above limit-16-4) stays PAUSED");
    t = feed(lm, t, 200, 15.0f);  // 50 s low
    t = feed(lm, t, 1, 21.0f);    // one reading above the resume threshold restarts the hold
    t = feed(lm, t, 200, 15.0f);  // 50 s low again
    check(lm.state() == LmState::Paused, "hold restarted by a reading >= threshold (2 x 50 s)");
    t = feed(lm, t, 45, 15.0f);
    check(lm.state() == LmState::Ok, "PAUSED -> OK after 60 s sustained below 20 A");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    t = feed(lm, t, 5, 45.0f);
    t = feed(lm, t, 100, 15.0f);
    t = feed(lm, t, 1, 0, false);  // invalid window restarts the hold
    t = feed(lm, t, 200, 15.0f);
    check(lm.state() == LmState::Paused, "invalid window restarts the resume hold");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    lm.noteSwitch(t);  // relay switched ON now (charging started)
    t = feed(lm, t, 5, 45.0f);
    check(lm.state() == LmState::Paused, "min-interval setup: paused 1.25 s after start");
    lm.noteSwitch(t);  // relay OFF immediately (OFF is never delayed)
    const uint32_t offAt = t;
    t = feed(lm, t, 245, 10.0f);  // 61 s low → state OK
    check(lm.state() == LmState::Ok, "state OK after 61 s low");
    check(!lm.autoResumeAllowed(t), "auto-resume blocked: < 2 min since the last relay switch");
    check(lm.msUntilSwitchAllowed(t) > 0 && lm.msUntilSwitchAllowed(t) <= 120000 - 61000, "remaining wait reported");
    t = offAt + 120000;
    lm.update(true, 10.0f, t);
    check(lm.autoResumeAllowed(t), "auto-resume allowed at 2 min after the last switch");
  }
  {
    LoadManager lm;
    uint32_t t = toOk(lm, 0);
    t = feed(lm, t, 7, 0, false);
    check(lm.state() == LmState::Ok, "7 invalid windows: still OK");
    t = feed(lm, t, 1, 0, false);
    check(lm.state() == LmState::Unavailable && !lm.chargingAllowed(), "8 invalid windows: UNAVAILABLE");
  }
  {
    LoadManager lm;
    lm.setLimit(32.0f);
    check(lm.resumeBelowA() == 12.0f, "resume threshold follows the configured limit (32-16-4 = 12 A)");
  }
  printf("\n%d checks, %d failure(s)\n", checks, failures);
  return failures ? 1 : 0;
}
