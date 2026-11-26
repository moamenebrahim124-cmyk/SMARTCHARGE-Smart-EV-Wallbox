#pragma once
// Wrap-safe elapsed-time check (pure C++, host-tested in test/test_relay_logic).
// Signed difference: a start time slightly AFTER `now` (taken later in the same
// tick) counts as "not elapsed" instead of wrapping to ~49 days.
#include <stdint.h>

inline bool elapsedMoreThan(uint32_t now, uint32_t since, uint32_t ms) {
  return (int32_t)(now - since) > (int32_t)ms;
}
