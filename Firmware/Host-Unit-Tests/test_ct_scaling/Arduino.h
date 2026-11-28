// Minimal host stub so metering code (via types.h) compiles with g++.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
using std::max;
using std::min;
inline size_t strlcpy(char* d, const char* s, size_t n) {
  const size_t l = strlen(s);
  if (n) { const size_t c = l < n - 1 ? l : n - 1; memcpy(d, s, c); d[c] = 0; }
  return l;
}
