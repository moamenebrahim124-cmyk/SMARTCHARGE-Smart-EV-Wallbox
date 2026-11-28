// Host tests (v1.8.0, step 11 follow-up):
//  1. Loop hang: the independent guard drops the coil in < 2000 ms after the last
//     heartbeat (simulated esp_timer ticks every kCoilGuardPeriodMs, worst-case phase).
//  2. After a guard drop the coil stays OFF while the logic still wants ON (latch):
//     a resumed loop cannot re-energize it.
//  3. After ANY reset (watchdog, panic, EN, brown-out) the coil cannot come back
//     without a NEW card grant: fresh RelayLogic refuses ON for the minimum OFF time,
//     a fresh CoilInterlock is OFF with logic OFF, and a fresh StartGuard has no
//     authorization, so a remembered / replayed authId is rejected.
//   g++ -std=c++14 -I../../smartcharge_wallbox/src test_coil_guard_timing.cpp -o t && ./t
#define DEMO_MODE 1
#define RELAY_HW_DISABLED 0
#include <cstdio>

#include "config.h"
#include "core/CoilInterlock.h"
#include "core/RelayLogic.h"
#include "core/StartGuard.h"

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

static CoilLimits limits() { return CoilLimits{cfg::kCoilHeartbeatMs, cfg::kMeasurementStaleMs, cfg::kDemoRelayHardLimitMs}; }
static CoilInputs onInputs(uint32_t now) {
  CoilInputs in;
  in.nowMs = now;
  in.hwEnabled = true;
  in.logicOn = true;
  in.heartbeatMs = now;
  in.haveWindow = true;
  in.lastValidWindowMs = now;
  in.gridPresent = true;
  return in;
}

// Coil ON at t=1000 with a last heartbeat at hb; the guard timer ticks every
// kCoilGuardPeriodMs starting at phase; returns the drop time - hb.
static uint32_t guardDropAfter(uint32_t hb, uint32_t phase) {
  CoilInterlock lock(limits());
  lock.evaluate(onInputs(hb));
  if (!lock.outputOn()) return 0xFFFFFFFF;
  for (uint32_t t = hb + phase; t < hb + 10000; t += cfg::kCoilGuardPeriodMs)
    if (lock.guard(t, hb)) return t - hb;
  return 0xFFFFFFFF;
}

int main() {
  test("guard drop < 2000 ms after the last heartbeat for every timer phase", [] {
    uint32_t worst = 0;
    for (uint32_t ph = 0; ph < cfg::kCoilGuardPeriodMs; ph++) {
      const uint32_t d = guardDropAfter(1000, ph);
      if (d > worst) worst = d;
      CHECK(d > cfg::kCoilHeartbeatMs);  // never early: a normal loop is not cut off
    }
    std::printf("    heartbeat %u ms, guard period %u ms -> worst-case drop %u ms (limit < 2000)\n",
                (unsigned)cfg::kCoilHeartbeatMs, (unsigned)cfg::kCoilGuardPeriodMs, (unsigned)worst);
    CHECK(worst < 2000);
    CHECK(worst <= cfg::kCoilHeartbeatMs + cfg::kCoilGuardPeriodMs);
  });

  test("guard drop is latched: a loop that resumes with logic still ON cannot re-energize", [] {
    CoilInterlock lock(limits());
    lock.evaluate(onInputs(1000));
    CHECK(lock.guard(1000 + cfg::kCoilHeartbeatMs + 1, 1000));
    CHECK(!lock.outputOn());
    // loop() comes back: fresh heartbeat, everything else healthy, logic still ON
    for (uint32_t t = 3000; t < 10000; t += 100) lock.evaluate(onInputs(t));
    CHECK(!lock.outputOn());
    CHECK(lock.latched() == CoilBlock::HeartbeatLost);
    // only a logic OFF releases the latch (a new card START is needed after that)
    CoilInputs off = onInputs(10000);
    off.logicOn = false;
    lock.evaluate(off);
    CHECK(!lock.outputOn());
    CHECK(lock.latched() == CoilBlock::None);
  });

  test("after a reset: fresh interlock is OFF and stays OFF while the logic is OFF", [] {
    CoilInterlock lock(limits());
    CHECK(!lock.outputOn());
    CoilInputs in = onInputs(500);
    in.logicOn = false;  // RelayLogic::boot() -> off
    for (uint32_t t = 500; t < 120000; t += 100) {
      in.nowMs = in.heartbeatMs = in.lastValidWindowMs = t;
      lock.evaluate(in);
      CHECK(!lock.outputOn());
    }
  });

  test("after a reset: RelayLogic refuses ON for the minimum OFF time", [] {
    RelayLogic logic(cfg::kRelayMinOffMs);
    logic.boot(80);  // GPIO12 driven LOW at ~80 ms after boot (measured)
    CHECK(!logic.isOn());
    CHECK(logic.requestOn(80 + cfg::kRelayMinOffMs - 1) == RelayRefusal::MinOffTime);
    CHECK(!logic.isOn());
  });

  test("after a reset: no card grant exists; a remembered authId is rejected", [] {
    StartGuard before;
    char id[16];
    std::snprintf(id, sizeof(id), "%s", before.grant(1000, 0x12345678u, "04E806"));
    CHECK(before.consume(id, 2000) == StartCheck::Ok);
    StartGuard after;  // RAM only: a reset starts from an empty guard
    CHECK(after.consume(id, 100) != StartCheck::Ok);
    CHECK(after.consume("", 100) != StartCheck::Ok);
    CHECK(!after.pending(100));
    CHECK(!after.isOwner("04E806"));  // a stop/start by the old card is not possible either
  });

  std::printf("\n%d checks, %d failures\n", checks, failures);
  return failures ? 1 : 0;
}
