#include "CardDirectory.h"

#include <Preferences.h>

static constexpr const char* kSimulatedAuthorizedUid = "04:A1:3C:4F:2A";  // sim/SimulatedHardware.h

void CardDirectory::begin(bool acceptSimulatedCard) {
  acceptSimulated_ = acceptSimulatedCard;
  Preferences p;
  p.begin("cards", true);
  count_ = min((int)p.getUChar("n", 0), cfg::kMaxCards);
  for (int i = 0; i < count_; i++) {
    char k[4];
    snprintf(k, sizeof(k), "u%d", i);
    strlcpy(entries_[i].uid, p.getString(k, "").c_str(), sizeof(entries_[i].uid));
    snprintf(k, sizeof(k), "l%d", i);
    strlcpy(entries_[i].label, p.getString(k, "User").c_str(), sizeof(entries_[i].label));
  }
  p.end();
}

void CardDirectory::save() {
  Preferences p;
  p.begin("cards", false);
  p.clear();
  p.putUChar("n", count_);
  for (int i = 0; i < count_; i++) {
    char k[4];
    snprintf(k, sizeof(k), "u%d", i);
    p.putString(k, entries_[i].uid);
    snprintf(k, sizeof(k), "l%d", i);
    p.putString(k, entries_[i].label);
  }
  p.end();
}

const char* CardDirectory::find(const char* uid) const {
  for (int i = 0; i < count_; i++) {
    if (strcasecmp(entries_[i].uid, uid) == 0) return entries_[i].label;
  }
  if (acceptSimulated_ && strcmp(uid, kSimulatedAuthorizedUid) == 0) return "Owner";
  return nullptr;
}

bool CardDirectory::add(const char* uid, const char* label) {
  if (!uid || !*uid || find(uid) || count_ >= cfg::kMaxCards) return false;
  strlcpy(entries_[count_].uid, uid, sizeof(entries_[count_].uid));
  strlcpy(entries_[count_].label, label && *label ? label : "User", sizeof(entries_[count_].label));
  count_++;
  save();
  return true;
}

bool CardDirectory::remove(int index) {
  if (index < 0 || index >= count_) return false;
  for (int i = index; i < count_ - 1; i++) entries_[i] = entries_[i + 1];
  count_--;
  save();
  return true;
}

void CardDirectory::clear() {
  count_ = 0;
  save();
}
