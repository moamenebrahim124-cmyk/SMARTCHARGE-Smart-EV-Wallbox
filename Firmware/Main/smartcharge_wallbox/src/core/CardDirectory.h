#pragma once
// Authorized RFID cards (UID → holder label), persisted in NVS.
// Authorization policy lives here / in WallboxController — never in the reader driver.

#include <Arduino.h>

#include "../config.h"

class CardDirectory {
 public:
  struct Entry {
    char uid[24];
    char label[16];
  };

  // acceptSimulatedCard: in RFID_SIMULATED builds the simulator's test card is
  // accepted from RAM (not persisted, so it never authorizes a real reader).
  void begin(bool acceptSimulatedCard);
  const char* find(const char* uid) const;  // label, or nullptr if unknown
  bool add(const char* uid, const char* label);  // false if known or full
  bool remove(int index);
  void clear();
  int count() const { return count_; }
  const Entry& at(int i) const { return entries_[i]; }

 private:
  void save();
  Entry entries_[cfg::kMaxCards];
  int count_ = 0;
  bool acceptSimulated_ = false;
};
