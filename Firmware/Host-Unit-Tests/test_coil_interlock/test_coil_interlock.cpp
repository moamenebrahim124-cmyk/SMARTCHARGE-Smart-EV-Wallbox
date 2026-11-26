// Host unit tests for the contactor-coil interlock (core/CoilInterlock.h), its
// composition with the relay switching policy (core/RelayLogic.h) and the
// AI-command origin policy (core/CommandOrigin.h). No Arduino, no hardware.
//   g++ -std=c++14 -I../../smartcharge_wallbox/src test_coil_interlock.cpp -o t && ./t
#include <cstdio>
#include <cstring>

#include "core/CoilInterlock.h"
#include "core/CommandOrigin.h"
#include "config.h"
#include "core/RelayLogic.h"
#include "core/SwitchTiming.h"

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

// A healthy, relay-live plant at time t with the logic ON.
static CoilInputs ok(uint32_t t) {
  CoilInputs in;
  in.nowMs = t;
  in.hwEnabled = true;
  in.logicOn = true;
  in.blockingFault = false;
  in.heartbeatMs = t;
  in.haveWindow = true;
  in.lastValidWindowMs = t;
  in.gridPresent = true;
  in.simulationActive = false;
  return in;
}

static CoilLimits limits(uint32_t maxOn = 0) {
  CoilLimits l;
  l.heartbeatMs = 2000;
  l.measurementStaleMs = 2000;
  l.maxOnMs = maxOn;
  return l;
}

// Simulates the firmware: RelayLogic decides "logic ON", the interlock decides the pin.
struct Coil {
  RelayLogic logic{2000};
  CoilInterlock lock{limits()};
  CoilInputs in;
  bool pin = false;
  void boot(uint32_t t) {
    logic.boot(t);
    in = ok(t);
    in.logicOn = false;
    step(t);
  }
  void step(uint32_t t) {
    in.nowMs = t;
    in.logicOn = logic.isOn();
    lock.evaluate(in);
    pin = lock.outputOn();
  }
};

int main() {
  // ── Startup / boot ──
  test("boot: output OFF, reason LOGIC_OFF", [] {
    Coil c;
    c.boot(0);
    CHECK(!c.pin);
    CHECK(c.lock.lastBlock() == CoilBlock::LogicOff);
  });

  test("default build (hw disabled): logic ON never drives the pin", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(10000);
    in.hwEnabled = false;
    CHECK(l.evaluate(in) == CoilBlock::HwDisabled);
    CHECK(!l.outputOn());
    for (uint32_t t = 10000; t < 20000; t += 100) {
      in.nowMs = in.heartbeatMs = in.lastValidWindowMs = t;
      l.evaluate(in);
      CHECK(!l.outputOn());
    }
  });

  test("RFID-authorized START after min OFF time: coil ON", [] {
    Coil c;
    c.boot(0);
    c.in.heartbeatMs = c.in.lastValidWindowMs = 3000;
    CHECK(c.logic.requestOn(3000) == RelayRefusal::None);
    c.step(3000);
    CHECK(c.pin);
    CHECK(c.lock.lastBlock() == CoilBlock::None);
  });

  test("START within the min OFF time after boot is refused by RelayLogic: coil stays OFF", [] {
    Coil c;
    c.boot(0);
    CHECK(c.logic.requestOn(500) == RelayRefusal::MinOffTime);
    c.in.heartbeatMs = c.in.lastValidWindowMs = 500;
    c.step(500);
    CHECK(!c.pin);
  });

  // ── Stop ──
  test("STOP: logic OFF -> coil OFF immediately, then a new START works", [] {
    Coil c;
    c.boot(0);
    c.logic.requestOn(3000);
    c.in.heartbeatMs = c.in.lastValidWindowMs = 3000;
    c.step(3000);
    CHECK(c.pin);
    c.logic.requestOff(4000, "stop");
    c.in.heartbeatMs = c.in.lastValidWindowMs = 4000;
    c.step(4000);
    CHECK(!c.pin);
    // min OFF time applies again
    CHECK(c.logic.requestOn(5000) == RelayRefusal::MinOffTime);
    CHECK(c.logic.requestOn(6000) == RelayRefusal::None);
    c.in.heartbeatMs = c.in.lastValidWindowMs = 6000;
    c.step(6000);
    CHECK(c.pin);
  });

  // ── Faults ──
  test("blocking fault: coil OFF at once, latched until the logic cycles", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    CHECK(l.evaluate(in) == CoilBlock::None);
    in.nowMs = 1100;
    in.heartbeatMs = in.lastValidWindowMs = 1100;
    in.blockingFault = true;
    CHECK(l.evaluate(in) == CoilBlock::Fault);
    CHECK(!l.outputOn());
    in.blockingFault = false;  // fault clears but the logic still says ON
    CHECK(l.evaluate(in) == CoilBlock::Fault);
    CHECK(!l.outputOn());
    in.logicOn = false;  // controller ends the session
    CHECK(l.evaluate(in) == CoilBlock::LogicOff);
    in.logicOn = true;  // a new, separately authorized START
    CHECK(l.evaluate(in) == CoilBlock::None);
    CHECK(l.outputOn());
  });

  test("RelayLogic: fault forces logic OFF and refuses ON while active", [] {
    RelayLogic r(2000);
    r.boot(0);
    CHECK(r.requestOn(3000) == RelayRefusal::None);
    CHECK(r.setFault(true, 3100));
    CHECK(!r.isOn());
    CHECK(r.requestOn(9000) == RelayRefusal::FaultActive);
    r.setFault(false, 9100);
    CHECK(r.requestOn(12000) == RelayRefusal::None);
  });

  // ── Loss of required communication / data ──
  test("controller heartbeat lost (loop stalled): coil OFF, latched", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    CHECK(l.evaluate(in) == CoilBlock::None);
    in.nowMs = 3001;  // heartbeat still 1000 -> 2001 ms old
    in.lastValidWindowMs = 3001;
    CHECK(l.evaluate(in) == CoilBlock::HeartbeatLost);
    CHECK(!l.outputOn());
    in.heartbeatMs = 3001;  // loop recovers
    CHECK(l.evaluate(in) == CoilBlock::HeartbeatLost);
    CHECK(!l.outputOn());
  });

  test("independent guard (timer task) drops the coil on a stale heartbeat", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    l.evaluate(in);
    CHECK(l.outputOn());
    CHECK(!l.guard(2500, 1000));  // 1.5 s old: fine
    CHECK(l.outputOn());
    CHECK(l.guard(3500, 1000));   // 2.5 s old: drop
    CHECK(!l.outputOn());
    CHECK(l.latched() == CoilBlock::HeartbeatLost);
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 3600;
    CHECK(l.evaluate(in) == CoilBlock::HeartbeatLost);  // loop cannot re-energize
    CHECK(!l.guard(3700, 1000));                         // already OFF: nothing to do
  });

  test("measurement stale while ON: coil OFF, latched", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    l.evaluate(in);
    in.nowMs = in.heartbeatMs = 3500;  // window still from t=1000
    CHECK(l.evaluate(in) == CoilBlock::MeasurementStale);
    in.lastValidWindowMs = 3500;
    CHECK(l.evaluate(in) == CoilBlock::MeasurementStale);
    CHECK(!l.outputOn());
  });

  test("no valid measurement since boot: START never energizes the coil", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(5000);
    in.haveWindow = false;
    in.lastValidWindowMs = 0;
    CHECK(l.evaluate(in) == CoilBlock::MeasurementStale);
    CHECK(!l.outputOn());
  });

  test("grid not present at turn-on: coil stays OFF (latched until logic cycles)", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    in.gridPresent = false;
    CHECK(l.evaluate(in) == CoilBlock::NoGrid);
    in.gridPresent = true;  // grid returns: no delayed energizing
    CHECK(l.evaluate(in) == CoilBlock::NoGrid);
    CHECK(!l.outputOn());
    in.logicOn = false;
    l.evaluate(in);
    in.logicOn = true;
    CHECK(l.evaluate(in) == CoilBlock::None);
  });

  test("grid flag is only checked at turn-on (controller debounces grid loss)", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    l.evaluate(in);
    in.gridPresent = false;  // one noisy window
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 1200;
    CHECK(l.evaluate(in) == CoilBlock::None);
    CHECK(l.outputOn());
  });

  // ── Simulator isolation ──
  test("simulation override active: coil never energized", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    in.simulationActive = true;
    CHECK(l.evaluate(in) == CoilBlock::SimulationActive);
    CHECK(!l.outputOn());
  });

  test("simulation override switched on while ON: coil OFF, latched", [] {
    CoilInterlock l(limits());
    CoilInputs in = ok(1000);
    l.evaluate(in);
    CHECK(l.outputOn());
    in.simulationActive = true;
    CHECK(l.evaluate(in) == CoilBlock::SimulationActive);
    in.simulationActive = false;
    CHECK(l.evaluate(in) == CoilBlock::SimulationActive);
    CHECK(!l.outputOn());
  });

  // ── Timeouts ──
  test("max ON time (DEMO 65 s): coil OFF at the limit, latched", [] {
    CoilInterlock l(limits(65000));
    CoilInputs in = ok(1000);
    CHECK(l.evaluate(in) == CoilBlock::None);
    for (uint32_t t = 1000; t < 66000; t += 500) {
      in.nowMs = in.heartbeatMs = in.lastValidWindowMs = t;
      CHECK(l.evaluate(in) == CoilBlock::None);
    }
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 66000;
    CHECK(l.evaluate(in) == CoilBlock::MaxOnTime);
    CHECK(!l.outputOn());
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 67000;
    CHECK(l.evaluate(in) == CoilBlock::MaxOnTime);
  });

  test("millis() wrap-around does not break the age checks", [] {
    CoilInterlock l(limits(10000));
    CoilInputs in = ok(0xFFFFF000u);
    CHECK(l.evaluate(in) == CoilBlock::None);
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 0x00000400u;  // 5 s later, wrapped
    CHECK(l.evaluate(in) == CoilBlock::None);
    CHECK(l.outputOn());
  });

  test("wire names are stable (telemetry hw.relayBlock)", [] {
    CHECK(std::strcmp(wire(CoilBlock::None), "NONE") == 0);
    CHECK(std::strcmp(wire(CoilBlock::HwDisabled), "HW_DISABLED") == 0);
    CHECK(std::strcmp(wire(CoilBlock::HeartbeatLost), "HEARTBEAT_LOST") == 0);
    CHECK(std::strcmp(wire(CoilBlock::SimulationActive), "SIMULATION_ACTIVE") == 0);
    CHECK(std::strcmp(wire(CoilBlock::MaxOnTime), "MAX_ON_TIME") == 0);
  });

  // ── AI command origin (advisory only) ──
  test("AI-originated commands may only STOP / PAUSE / read", [] {
    CHECK(origin::isAdvisory("ai-ap_123"));
    CHECK(!origin::isAdvisory("app-123"));
    CHECK(!origin::isAdvisory(""));
    CHECK(!origin::isAdvisory(nullptr));
    CHECK(!origin::refuse("ai-x", "STOP_CHARGING"));
    CHECK(!origin::refuse("ai-x", "PAUSE_CHARGING"));
    CHECK(!origin::refuse("ai-x", "GET_STATUS"));
    CHECK(origin::refuse("ai-x", "START_CHARGING"));
    CHECK(origin::refuse("ai-x", "RESUME_CHARGING"));
    CHECK(origin::refuse("ai-x", "CLEAR_FAULTS"));
    CHECK(origin::refuse("ai-x", "SET_CONFIG"));
    CHECK(origin::refuse("ai-x", "REQUEST_AUTHORIZATION"));
    CHECK(!origin::refuse("c-123", "RESUME_CHARGING"));  // user's own app command: normal checks apply
  });

  // ── Session length limits (commissioned profile) ──
  test("commissioned limits: clean stop at 24 h, hard backstop 2 min later; 24 h at 16 A covers ~88 kWh", [] {
    CHECK(cfg::kCommissionedMaxSessionMs == 24UL * 3600UL * 1000UL);
    CHECK(cfg::kCommissionedMaxOnMs == cfg::kCommissionedMaxSessionMs + 120000UL);
    const double kwhAt16A = 16.0 * 230.0 * (cfg::kCommissionedMaxSessionMs / 3600000.0) / 1000.0;
    CHECK(kwhAt16A > 85.0);  // 0-100 % of an ~80 kWh battery incl. ~10 % charging losses
    CHECK(cfg::kDemoMaxChargingMs < cfg::kDemoRelayHardLimitMs);
  });

  test("interlock with the commissioned backstop: a 23.9 h session keeps the coil ON", [] {
    CoilInterlock l(limits(cfg::kCommissionedMaxOnMs));
    CoilInputs in = ok(1000);
    CHECK(l.evaluate(in) == CoilBlock::None);
    const uint32_t t = 1000 + 86040000UL;  // 23.9 h later
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = t;
    CHECK(l.evaluate(in) == CoilBlock::None);
    CHECK(l.outputOn());
    in.nowMs = in.heartbeatMs = in.lastValidWindowMs = 1000 + cfg::kCommissionedMaxOnMs;
    CHECK(l.evaluate(in) == CoilBlock::MaxOnTime);
  });

  // ── Anti-chatter: minimum contactor ON / OFF time (30-60 s) ──
  test("configured min ON / OFF times are within 30-60 s and the relay driver uses the same min OFF", [] {
    CHECK(cfg::kContactorMinOnMs >= 30000 && cfg::kContactorMinOnMs <= 60000);
    CHECK(cfg::kContactorMinOffMs >= 30000 && cfg::kContactorMinOffMs <= 60000);
    CHECK(cfg::kRelayMinOffMs == cfg::kContactorMinOffMs);
  });

  test("min OFF: no ON within 30 s of a reset", [] {
    SwitchTiming t(30000, 30000);
    t.boot(1000);
    CHECK(t.onBlockedForMs(1000) == 30000);
    CHECK(t.onBlockedForMs(20000) == 11000);
    CHECK(t.onBlockedForMs(31000) == 0);
  });

  test("min OFF: STOP then START 10 s later is blocked for 20 s more; 30 s later allowed", [] {
    SwitchTiming t(30000, 30000);
    t.boot(0);
    t.note(true, 40000);
    t.note(false, 100000);  // STOP
    CHECK(t.onBlockedForMs(110000) == 20000);
    CHECK(t.onBlockedForMs(130000) == 0);
  });

  test("min ON: an automatic (load-management) OFF waits until ON for 30 s", [] {
    SwitchTiming t(30000, 30000);
    t.boot(0);
    t.note(true, 50000);
    CHECK(t.autoOffBlockedForMs(55000) == 25000);
    CHECK(t.autoOffBlockedForMs(80000) == 0);
  });

  test("min ON does not apply while OFF; min OFF does not apply while ON; repeated notes are not edges", [] {
    SwitchTiming t(30000, 30000);
    t.boot(0);
    CHECK(t.autoOffBlockedForMs(1000) == 0);
    t.note(true, 40000);
    CHECK(t.onBlockedForMs(41000) == 0);
    t.note(true, 45000);
    CHECK(t.autoOffBlockedForMs(60000) == 10000);
  });

  test("chatter is bounded: at most one ON per (min ON + min OFF) under a request every second", [] {
    SwitchTiming t(30000, 30000);
    t.boot(0);
    int ons = 0;
    for (uint32_t now = 0; now < 600000; now += 1000) {
      if (!t.on() && t.onBlockedForMs(now) == 0) {
        t.note(true, now);
        ons++;
      } else if (t.on() && t.autoOffBlockedForMs(now) == 0) {
        t.note(false, now);
      }
    }
    CHECK(ons <= 600000 / 60000 + 1);
  });

  std::printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
