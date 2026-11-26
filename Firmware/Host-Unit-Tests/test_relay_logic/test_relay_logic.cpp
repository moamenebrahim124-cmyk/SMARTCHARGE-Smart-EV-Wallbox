// Host unit tests for the relay switching policy (no Arduino, no hardware).
// Build & run:  g++ -std=c++17 -Wall -Wextra -I../../smartcharge_wallbox/src test_relay_logic.cpp -o t && ./t
#include <cstdio>
#include <cstring>

#include "core/Elapsed.h"
#include "core/RelayLogic.h"
#include "core/StartGuard.h"

static int failures = 0, checks = 0;
#define CHECK(cond)                                                     \
  do {                                                                  \
    ++checks;                                                           \
    if (!(cond)) {                                                      \
      ++failures;                                                       \
      std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond);     \
    }                                                                   \
  } while (0)

static void test(const char* name, void (*fn)()) {
  const int before = failures;
  fn();
  std::printf("%s  %s\n", failures == before ? "PASS" : "FAIL", name);
}

int main() {
  test("boot -> OFF, no fault", [] {
    RelayLogic r(2000);
    r.boot(1000);
    CHECK(!r.isOn());
    CHECK(!r.faultActive());
    CHECK(std::strcmp(r.lastReason(), "boot") == 0);
  });

  test("ON refused during the minimum OFF time after boot (reset loop cannot chatter)", [] {
    RelayLogic r(2000);
    r.boot(1000);
    CHECK(r.requestOn(1500) == RelayRefusal::MinOffTime);
    CHECK(!r.isOn());
    CHECK(r.requestOn(3000) == RelayRefusal::None);
    CHECK(r.isOn());
  });

  test("authorized -> ON, request OFF -> OFF immediately", [] {
    RelayLogic r(2000);
    r.boot(0);
    CHECK(r.requestOn(5000) == RelayRefusal::None);
    CHECK(r.isOn());
    CHECK(r.requestOff(5001, "session end"));
    CHECK(!r.isOn());
    CHECK(std::strcmp(r.lastReason(), "session end") == 0);
    CHECK(!r.requestOff(5002));  // already OFF: no change
  });

  test("unauthorized / denied -> stays OFF (forceOff on an OFF relay is harmless)", [] {
    RelayLogic r(2000);
    r.boot(0);
    CHECK(!r.forceOff(4000, "ACCESS_DENIED"));
    CHECK(!r.isOn());
  });

  test("fault while ON -> OFF immediately", [] {
    RelayLogic r(2000);
    r.boot(0);
    r.requestOn(5000);
    CHECK(r.setFault(true, 6000));
    CHECK(!r.isOn());
    CHECK(std::strcmp(r.lastReason(), "fault") == 0);
  });

  test("start request during fault -> refused; allowed again after fault clears + min OFF", [] {
    RelayLogic r(2000);
    r.boot(0);
    r.setFault(true, 3000);
    CHECK(r.requestOn(10000) == RelayRefusal::FaultActive);
    CHECK(!r.isOn());
    r.setFault(false, 11000);
    CHECK(r.requestOn(11000) == RelayRefusal::None);  // OFF since boot at 0 → min OFF long passed
    CHECK(r.isOn());
  });

  test("anti-chatter: ON again only after the minimum OFF time", [] {
    RelayLogic r(2000);
    r.boot(0);
    r.requestOn(3000);
    r.requestOff(4000);
    CHECK(r.requestOn(5999) == RelayRefusal::MinOffTime);
    CHECK(r.requestOn(6000) == RelayRefusal::None);
  });

  test("millis() wrap-around does not block or allow early switching", [] {
    RelayLogic r(2000);
    const uint32_t nearWrap = 0xFFFFFF00u;
    r.boot(nearWrap);
    CHECK(r.requestOn(nearWrap + 1000) == RelayRefusal::MinOffTime);  // wraps past 0
    CHECK(r.requestOn(nearWrap + 2100) == RelayRefusal::None);
  });

  test("repeated ON while ON is accepted and changes nothing", [] {
    RelayLogic r(2000);
    r.boot(0);
    r.requestOn(3000);
    CHECK(r.requestOn(3001) == RelayRefusal::None);
    CHECK(r.isOn());
  });

  test("auth timing: verification start later than `now` is NOT elapsed (Checking card... regression)", [] {
    CHECK(!elapsedMoreThan(1000, 1001, 1200));  // stamped 1 ms after now: old unsigned code finished at once
    CHECK(!elapsedMoreThan(2200, 1001, 1200));
    CHECK(elapsedMoreThan(2202, 1001, 1200));
    CHECK(elapsedMoreThan(0x00000400u, 0xFFFFFF00u, 1200));  // across the millis() wrap: 1280 ms elapsed
  });

  // ── START authorization guard ──
  test("stale START (no authorization granted / after return to IDLE) is rejected", [] {
    StartGuard g;
    CHECK(g.consume("deadbeef", 1000) == StartCheck::NoAuthorization);
    g.grant(1000, 0xdeadbeef, "AA:BB:E8:06");
    g.clear();  // cancel / expiry / session end / fault / grid loss / reboot
    CHECK(g.consume("deadbeef", 1500) == StartCheck::NoAuthorization);
    CHECK(std::strcmp(g.authId(), "") == 0);
  });

  test("START carrying a previous session's authId is rejected", [] {
    StartGuard g;
    g.grant(1000, 0x11111111, "AA:BB:E8:06");
    const char old[] = "11111111";
    g.clear();
    g.grant(5000, 0x22222222, "AA:BB:E8:06");  // new card tap → new authorization
    CHECK(g.consume(old, 5100) == StartCheck::WrongAuthorization);
    CHECK(g.consume(nullptr, 5100) == StartCheck::WrongAuthorization);
    CHECK(g.consume("22222222", 5200) == StartCheck::Ok);
  });

  test("duplicate START: authorization is single use; replayed command IDs are detected", [] {
    StartGuard g;
    g.grant(0, 0xabcdef01, "AA:BB:E8:06");
    CHECK(g.consume("abcdef01", 100) == StartCheck::Ok);
    CHECK(g.consume("abcdef01", 200) == StartCheck::NoAuthorization);  // replay of the same START
    CommandIdCache ids;
    CHECK(!ids.seen("c-1a2b-7"));
    CHECK(ids.seen("c-1a2b-7"));  // same command ID again → duplicate
    CHECK(!ids.seen("c-1a2b-8"));
    CHECK(!ids.seen(""));         // no ID carries no identity
    CHECK(!ids.seen(""));
  });

  test("START expires 60 s after ACCESS_GRANTED", [] {
    StartGuard g;
    g.grant(10000, 0x01020304, "AA:BB:E8:06");
    CHECK(g.pending(69999));
    CHECK(g.expired(70001));
    CHECK(g.consume("01020304", 70001) == StartCheck::Expired);
    CHECK(g.consume("01020304", 70002) == StartCheck::NoAuthorization);
  });

  test("authorization granted but no user press -> no START ever happens by itself", [] {
    StartGuard g;
    g.grant(0, 0x5a5a5a5a, "AA:BB:E8:06");
    // Nothing calls consume(): the guard never starts anything on its own,
    // it only reports a pending authorization until it expires.
    for (uint32_t t = 0; t <= 60000; t += 5000) CHECK(g.pending(t));
    CHECK(!g.pending(60001));
    CHECK(g.expired(60001));
  });

  test("card ownership: only the granted card owns the session", [] {
    StartGuard g;
    g.grant(0, 1, "AA:BB:E8:06");
    CHECK(g.consume("00000001", 10) == StartCheck::Ok);
    CHECK(g.isOwner("AA:BB:E8:06"));   // same card while charging → stop
    CHECK(!g.isOwner("11:22:23:07"));  // other card → ignored
    CHECK(!g.isOwner(nullptr));
    g.clear();
    CHECK(!g.isOwner("AA:BB:E8:06"));  // after the session no card owns it
  });

  std::printf("\n%d checks, %d failure(s)\n", checks, failures);
  return failures ? 1 : 0;
}
