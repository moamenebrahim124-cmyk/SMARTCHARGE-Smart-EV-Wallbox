#pragma once
// Quiet-bus gate (fw 1.7.4). Measured on the real board 2026-11-28
// (test_results/ct_noise_proof_20261128): MFRC522 SPI polling plus its
// always-on 13.56 MHz antenna added ~7.5 mV RMS and TFT bus activity ~5 mV RMS
// to the CT pin noise (2.4 mV with both off, 14.8 mV with both on).
//
// Rule: noisy peripherals (RFID SPI + antenna, TFT parallel bus) only run
// while NO measurement window is being sampled.
//   - The metering task holds the gate for each 200 ms sampling window.
//   - RFID polls and TFT draws take it in the gap between windows (~45 ms).
// Fail-safe: metering waits at most kMeterWaitMs; if a peripheral still holds
// the gate (stuck SPI), the window is sampled anyway and counted as a quiet
// miss. Measurement freshness (coil interlock) never depends on a peripheral.
//
// Mutex policy M: bool tryLockFor(uint32_t ms); void unlock(). Firmware uses a
// FreeRTOS mutex, the host test std::timed_mutex.

#include <atomic>
#include <cstdint>

template <class M>
class QuietBusT {
 public:
  static constexpr uint32_t kMeterWaitMs = 100;  // metering never waits longer for a peripheral

  explicit QuietBusT(M& m) : m_(m) {}

  // Metering: start of a sampling window. Returns true if the bus is quiet
  // (gate held); false = sampled anyway after kMeterWaitMs (quiet miss).
  bool beginSampling() {
    const bool got = m_.tryLockFor(kMeterWaitMs);
    if (!got) misses_++;
    held_ = got;
    return got;
  }
  void endSampling() {
    if (held_) {
      held_ = false;
      m_.unlock();
    }
  }

  // Peripheral (RFID poll / TFT draw): wait up to waitMs for a gap between
  // windows. false = skip this activity now (try again later).
  bool acquire(uint32_t waitMs) { return m_.tryLockFor(waitMs); }
  void release() { m_.unlock(); }

  uint32_t quietMisses() const { return misses_.load(); }

  // RAII for peripherals.
  class Guard {
   public:
    Guard(QuietBusT& b, uint32_t waitMs) : b_(b), ok_(b.acquire(waitMs)) {}
    ~Guard() { release(); }
    void release() {  // give the bus back early (e.g. before sleeping)
      if (ok_) { ok_ = false; b_.release(); }
    }
    explicit operator bool() const { return ok_; }
    Guard(const Guard&) = delete;
    Guard& operator=(const Guard&) = delete;

   private:
    QuietBusT& b_;
    bool ok_;
  };

 private:
  M& m_;
  bool held_ = false;  // touched by the metering task only
  std::atomic<uint32_t> misses_{0};
};

#ifdef ARDUINO
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>

struct FreeRtosQuietMutex {
  SemaphoreHandle_t h = xSemaphoreCreateMutex();
  bool tryLockFor(uint32_t ms) { return h && xSemaphoreTake(h, pdMS_TO_TICKS(ms)) == pdTRUE; }
  void unlock() { xSemaphoreGive(h); }
};
using QuietBus = QuietBusT<FreeRtosQuietMutex>;
QuietBus& quietBus();  // single instance (MeasurementEngine.cpp)
#endif
