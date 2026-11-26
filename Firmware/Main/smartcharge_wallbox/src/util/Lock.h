#pragma once
// One recursive mutex guards the controller: it is touched from loop(), the
// AsyncTCP task (HTTP/WebSocket callbacks) and the serial console.

#include <Arduino.h>
#include <freertos/semphr.h>

inline SemaphoreHandle_t stateMutex() {
  static SemaphoreHandle_t m = xSemaphoreCreateRecursiveMutex();
  return m;
}

class StateLock {
 public:
  StateLock() { xSemaphoreTakeRecursive(stateMutex(), portMAX_DELAY); }
  ~StateLock() { xSemaphoreGiveRecursive(stateMutex()); }
  StateLock(const StateLock&) = delete;
  StateLock& operator=(const StateLock&) = delete;
};
