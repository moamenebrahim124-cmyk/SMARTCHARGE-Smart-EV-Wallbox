// Host tests: undervoltage policy (core/UndervoltagePolicy.h) and the single
// automatic-resume gate (core/AutoResume.h). Run 6.
// Build & run:  g++ -std=c++17 -Wall -Wextra -I../../smartcharge_wallbox/src test_undervoltage.cpp -o t && ./t
#include <cstdio>

#include "core/AutoResume.h"
#include "core/UndervoltagePolicy.h"

static int checks = 0, failures = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) failures++;
  printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

// Feed windows of `v` volts, 250 ms apart, for `ms` milliseconds. Returns the new time.
static uint32_t feed(UndervoltagePolicy& p, uint32_t t, uint32_t ms, float v, bool valid = true) {
  const uint32_t end = t + ms;
  for (; t < end; t += 250) p.update(valid, v, t);
  p.update(valid, v, t);  // window exactly at the end of the span
  return t;
}

int main() {
  {
    UndervoltagePolicy p;
    check(p.config().stopBelowV == 195.0f && p.config().stopAfterMs == 10000 && p.config().resumeAtV == 200.0f &&
              p.config().resumeAfterMs == 30000,
          "defaults: stop < 195 V for 10 s, resume >= 200 V for 30 s");
    check(p.state() == UvState::Ok && p.chargingAllowed(), "boot: OK");
  }
  {
    UndervoltagePolicy p;
    feed(p, 0, 9000, 194.0f);
    check(p.state() == UvState::Ok && p.lowPending(), "194 V for 9 s: no stop (LOW_PENDING)");
  }
  {
    UndervoltagePolicy p;
    feed(p, 0, 10000, 194.0f);
    check(p.state() == UvState::Undervoltage && !p.chargingAllowed(), "194 V for 10 s: stop (UNDERVOLTAGE)");
    check(p.events() == 1, "one undervoltage event counted");
  }
  {
    UndervoltagePolicy p;
    uint32_t t = feed(p, 0, 8000, 194.0f);
    t = feed(p, t + 250, 0, 196.0f);  // one window at/above 195 V restarts the timer
    t = feed(p, t + 250, 9000, 194.0f);
    check(p.state() == UvState::Ok, "short dips: 8 s low + 1 window 196 V + 9 s low -> no stop");
    feed(p, t + 250, 1000, 194.0f);
    check(p.state() == UvState::Undervoltage, "... then 10 s continuous low -> stop");
  }
  {
    UndervoltagePolicy p;
    uint32_t t = feed(p, 0, 6000, 194.0f);
    t = feed(p, t + 250, 2000, 0, false);  // invalid windows: neither count nor reset
    t = feed(p, t + 250, 1500, 194.0f);
    check(p.state() == UvState::Undervoltage, "invalid windows do not reset the stop timer");
  }
  {
    UndervoltagePolicy p;
    uint32_t t = feed(p, 0, 10000, 194.0f);
    t = feed(p, t + 250, 120000, 199.0f);
    check(p.state() == UvState::Undervoltage, "recovery at 199 V (2 min): no resume (hysteresis)");
    t = feed(p, t + 250, 29000, 200.0f);
    check(p.state() == UvState::Undervoltage && p.recovering(), "200 V for 29 s: still UNDERVOLTAGE (RECOVERING)");
    t = feed(p, t + 250, 1000, 200.0f);
    check(p.state() == UvState::Ok, "200 V for 30 s: policy allows charging again");
  }
  {
    UndervoltagePolicy p;
    uint32_t t = feed(p, 0, 10000, 190.5f);
    t = feed(p, t + 250, 20000, 205.0f);
    t = feed(p, t + 250, 0, 199.0f);  // one window below resume restarts the hold
    t = feed(p, t + 250, 20000, 205.0f);
    check(p.state() == UvState::Undervoltage, "resume hold restarted by one window < 200 V");
    t = feed(p, t + 250, 0, 0, false);  // invalid window also restarts the hold (conservative)
    feed(p, t + 250, 29000, 205.0f);
    check(p.state() == UvState::Undervoltage, "resume hold restarted by an invalid window");
  }
  {
    UndervoltagePolicy p;
    feed(p, 0, 600000, 205.0f);
    check(p.state() == UvState::Ok && !p.lowPending(), "Egyptian evening 205 V for 10 min: charges normally");
    UndervoltagePolicy q;
    feed(q, 0, 600000, 200.0f);
    check(q.state() == UvState::Ok, "200-210 V band: 200 V sustained never stops");
  }

  // Configuration validation.
  {
    UvConfig c;
    check(UndervoltagePolicy::validate(c) == nullptr, "default configuration valid");
    c.stopBelowV = 190.0f;
    check(UndervoltagePolicy::validate(c) != nullptr, "stop threshold 190 V (= VA-Protector trip) rejected");
    c.stopBelowV = 185.0f;
    check(UndervoltagePolicy::validate(c) != nullptr, "stop threshold 185 V (< 190 V) rejected");
    c.stopBelowV = 190.1f;
    check(UndervoltagePolicy::validate(c) == nullptr, "stop threshold 190.1 V accepted");
    UvConfig d;
    d.resumeAtV = 195.0f;
    check(UndervoltagePolicy::validate(d) != nullptr, "resume <= stop rejected (no hysteresis)");
    UvConfig e;
    e.stopAfterMs = 0;
    check(UndervoltagePolicy::validate(e) != nullptr, "stop delay 0 s rejected");
    UvConfig f;
    f.resumeAfterMs = 1000;
    check(UndervoltagePolicy::validate(f) != nullptr, "resume delay 1 s rejected");

    UndervoltagePolicy p;
    UvConfig bad;
    bad.stopBelowV = 189.0f;
    check(!p.configure(bad) && p.config().stopBelowV == 195.0f, "configure(<=190 V) refused, old config kept");
    UvConfig good;
    good.stopBelowV = 198.0f;
    good.stopAfterMs = 5000;
    good.resumeAtV = 205.0f;
    good.resumeAfterMs = 60000;
    check(p.configure(good) && p.config().stopBelowV == 198.0f, "configure(valid) applied");
    feed(p, 0, 5000, 197.0f);
    check(p.state() == UvState::Undervoltage, "configured 198 V / 5 s stops after 5 s at 197 V");
  }

  // Automatic resume: the normal path only.
  {
    AutoResumeInputs in;
    in.paused = true;
    in.pausedByUv = true;
    in.minSwitchElapsed = true;
    in.preconditionsOk = true;
    check(autoResumeAllowed(in), "UV cleared + preconditions + min switch interval -> resume");
    AutoResumeInputs a = in;
    a.uvOk = false;
    check(!autoResumeAllowed(a), "undervoltage still active -> no resume");
    AutoResumeInputs b = in;
    b.preconditionsOk = false;
    check(!autoResumeAllowed(b), "preconditions fail (fault / grid / LM) -> no resume");
    AutoResumeInputs c = in;
    c.minSwitchElapsed = false;
    check(!autoResumeAllowed(c), "minimum relay switch interval not elapsed -> no resume");
    AutoResumeInputs d = in;
    d.pausedByUv = false;
    check(!autoResumeAllowed(d), "user pause is never resumed automatically");
    AutoResumeInputs e = in;
    e.pausedByLm = true;
    e.lmOk = false;
    check(!autoResumeAllowed(e), "paused by UV and LM: LM still active -> no resume");
    AutoResumeInputs f = in;
    f.paused = false;
    check(!autoResumeAllowed(f), "session not paused -> nothing to resume");
  }

  printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
