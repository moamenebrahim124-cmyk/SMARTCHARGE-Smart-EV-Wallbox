// Host test: quiet-bus gate (util/QuietBus.h). Real threads, std::timed_mutex.
// Checks: no RFID/TFT activity ever overlaps a sampling window; peripherals
// still get regular slots (no starvation); a peripheral that hangs on the bus
// cannot stall metering (window sampled after kMeterWaitMs, quiet miss counted).
// Build & run: g++ -std=c++17 -O2 -pthread -I../../smartcharge_wallbox/src test_quiet_bus.cpp -o t && ./t
#include <atomic>
#include <chrono>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

#include "util/QuietBus.h"

using Clock = std::chrono::steady_clock;
using std::chrono::milliseconds;

struct StdQuietMutex {
  std::timed_mutex m;
  bool tryLockFor(uint32_t ms) { return m.try_lock_for(milliseconds(ms)); }
  void unlock() { m.unlock(); }
};

static int failures = 0, checks = 0;
static void check(bool ok, const char* what, double got) {
  checks++;
  if (!ok) failures++;
  printf("%s  %-66s (%.2f)\n", ok ? "PASS" : "FAIL", what, got);
}

struct Iv { double a, b; };
static double ms(Clock::time_point t, Clock::time_point t0) { return std::chrono::duration<double, std::milli>(t - t0).count(); }

int main() {
  // 1) Normal operation: metering 20 ms windows + 5 ms gap; RFID 3 ms polls; TFT 2 ms draws.
  {
    StdQuietMutex mx;
    QuietBusT<StdQuietMutex> bus(mx);
    std::vector<Iv> win, act;
    std::mutex logm;
    std::atomic<bool> stop{false};
    const auto t0 = Clock::now();
    int rfidPolls = 0, tftDraws = 0;
    std::thread meter([&] {
      for (int k = 0; k < 60; k++) {
        bus.beginSampling();
        const auto a = Clock::now();
        std::this_thread::sleep_for(milliseconds(20));
        const auto b = Clock::now();
        bus.endSampling();
        { std::lock_guard<std::mutex> l(logm); win.push_back({ms(a, t0), ms(b, t0)}); }
        std::this_thread::sleep_for(milliseconds(5));
      }
      stop = true;
    });
    auto periph = [&](int durMs, int periodMs, int& count) {
      while (!stop) {
        QuietBusT<StdQuietMutex>::Guard g(bus, 30);
        if (g) {
          const auto a = Clock::now();
          std::this_thread::sleep_for(milliseconds(durMs));
          const auto b = Clock::now();
          std::lock_guard<std::mutex> l(logm);
          act.push_back({ms(a, t0), ms(b, t0)});
          count++;
        }
        if (g) {}  // guard released at scope end, then idle
        std::this_thread::sleep_for(milliseconds(periodMs));
      }
    };
    std::thread rfid([&] { periph(3, 8, rfidPolls); });
    std::thread tft([&] { periph(2, 15, tftDraws); });
    meter.join(); rfid.join(); tft.join();
    int overlaps = 0;
    for (const auto& w : win)
      for (const auto& x : act)
        if (x.a < w.b && w.a < x.b) overlaps++;
    check(win.size() == 60, "all 60 windows sampled", (double)win.size());
    check(overlaps == 0, "no RFID/TFT activity overlaps a sampling window", overlaps);
    check(bus.quietMisses() == 0, "no quiet misses when peripherals behave", bus.quietMisses());
    check(rfidPolls >= 30, "RFID still polls regularly (>= 1 per 2 windows)", rfidPolls);
    check(tftDraws >= 20, "TFT still draws regularly", tftDraws);
  }

  // 2) Fail-safe: a peripheral hangs holding the bus for 1 s.
  {
    StdQuietMutex mx;
    QuietBusT<StdQuietMutex> bus(mx);
    std::atomic<bool> holding{false};
    std::thread hung([&] {
      bus.acquire(1000);
      holding = true;
      std::this_thread::sleep_for(milliseconds(1000));
      bus.release();
    });
    while (!holding) std::this_thread::yield();
    const auto t0 = Clock::now();
    int windows = 0;
    while (ms(Clock::now(), t0) < 600) {
      bus.beginSampling();
      std::this_thread::sleep_for(milliseconds(20));
      bus.endSampling();
      windows++;
    }
    hung.join();
    const double perWin = 600.0 / windows;
    check(windows >= 4, "metering keeps sampling while a peripheral hangs on the bus", windows);
    check(perWin < QuietBusT<StdQuietMutex>::kMeterWaitMs + 40, "wait per window bounded by kMeterWaitMs (ms per window)", perWin);
    check(bus.quietMisses() == (uint32_t)windows, "every such window counted as a quiet miss", bus.quietMisses());
    // After the hang: gate works normally again and is not left locked.
    check(bus.beginSampling(), "gate free again after the peripheral releases", 1);
    bus.endSampling();
    check(bus.acquire(0), "endSampling() released the gate", 1);
    bus.release();
  }

  // 3) endSampling() after a miss must not unlock a gate it does not hold.
  {
    StdQuietMutex mx;
    QuietBusT<StdQuietMutex> bus(mx);
    std::atomic<bool> holding{false}, done{false};
    std::thread p([&] { bus.acquire(100); holding = true; while (!done) std::this_thread::sleep_for(milliseconds(1)); bus.release(); });
    while (!holding) std::this_thread::yield();
    check(!bus.beginSampling(), "beginSampling() reports a miss while held", 0);
    bus.endSampling();  // must not release the peripheral's lock
    check(!bus.acquire(0), "peripheral still owns the gate after a missed window", 0);
    done = true;
    p.join();
  }

  printf("\n%d checks, %d failure(s)\n", checks, failures);
  return failures ? 1 : 0;
}
