#pragma once
// Command-origin policy — pure C++ (no Arduino), host-tested in
// test/test_coil_interlock.
//
// The backend queues commands that come from an AI-assistant proposal (approved
// by the user in the app) with an ID prefixed "ai-" (cloud/lib/mission_control.js).
// The AI is ADVISORY ONLY: a command of that origin may only move the wallbox
// to a SAFER state. Anything that can energize the contactor coil (START,
// RESUME), clear faults or change configuration is refused here, on the ESP32,
// whatever the backend did (defense in depth).

#include <string.h>

namespace origin {

constexpr const char* kAdvisoryPrefix = "ai-";

inline bool isAdvisory(const char* id) { return id && strncmp(id, kAdvisoryPrefix, strlen(kAdvisoryPrefix)) == 0; }

/// Commands an advisory (AI) origin may execute: they can only de-energize or read.
inline bool advisoryAllowed(const char* cmd) {
  if (!cmd) return false;
  return strcmp(cmd, "STOP_CHARGING") == 0 || strcmp(cmd, "PAUSE_CHARGING") == 0 || strncmp(cmd, "GET_", 4) == 0;
}

/// True when the command must be refused because of its origin.
inline bool refuse(const char* id, const char* cmd) { return isAdvisory(id) && !advisoryAllowed(cmd); }

}  // namespace origin
