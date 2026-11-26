#pragma once
#include "../config.h"
#include "../types.h"

struct SessionRecord {
  char id[12] = {0};
  char user[16] = {0};
  uint32_t startMs = 0;
  uint32_t endMs = 0;
  bool ended = false;
  SessionStatus status = SessionStatus::Active;
  double energyWh = 0;
  float peakW = 0;
  double sumV = 0, sumI = 0, sumPf = 0, sumF = 0;
  uint32_t nV = 0, nI = 0, nPf = 0, nF = 0;
  float profile[cfg::kMaxProfilePoints];
  uint16_t nProfile = 0;
  uint16_t profileStepS = cfg::kProfileStepS;
  uint32_t lastProfileMs = 0;

  uint32_t durationMs(uint32_t now) const { return (ended ? endMs : now) - startMs; }
  float avgPowerW(uint32_t now) const {
    const double h = durationMs(now) / 3.6e6;
    return h > 0 ? energyWh / h : 0;
  }
};

struct EventRecord {
  uint32_t id = 0;
  uint32_t atMs = 0;
  const char* kind = "INFO";   // SystemEventType wire name (static string)
  Severity severity = Severity::Info;
  char msg[100] = {0};
};
