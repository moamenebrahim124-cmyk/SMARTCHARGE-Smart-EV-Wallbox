#pragma once
// START authorization guard — pure C++ (no Arduino), host-tested in
// test/test_relay_logic.
//
// * ACCESS_GRANTED issues a fresh authorization ID (authId) bound to the card.
// * START is accepted only with that authId, once, within kValidMs of the
//   grant. Any return to IDLE (cancel, expiry, session end, fault, grid loss,
//   reboot) clears it, so a START from an earlier flow can never match.
// * The card that was granted "owns" the session: tapping the SAME card while
//   charging stops it; any other card is ignored.
// * CommandIdCache remembers recent command IDs so a replayed command (same
//   ID) is rejected.

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "Elapsed.h"

enum class StartCheck : uint8_t { Ok, NoAuthorization, WrongAuthorization, Expired };

inline const char* wire(StartCheck c) {
  switch (c) {
    case StartCheck::Ok: return "OK";
    case StartCheck::NoAuthorization: return "NO_AUTHORIZATION";
    case StartCheck::WrongAuthorization: return "WRONG_AUTHORIZATION";
    case StartCheck::Expired: return "EXPIRED";
  }
  return "NO_AUTHORIZATION";
}

class StartGuard {
 public:
  static constexpr uint32_t kValidMs = 60000;

  /// ACCESS_GRANTED: new authId from [random], bound to [cardUid].
  const char* grant(uint32_t nowMs, uint32_t random, const char* cardUid) {
    snprintf(authId_, sizeof(authId_), "%08lx", (unsigned long)random);
    strncpy(ownerUid_, cardUid ? cardUid : "", sizeof(ownerUid_) - 1);
    ownerUid_[sizeof(ownerUid_) - 1] = 0;
    grantedMs_ = nowMs;
    active_ = true;
    return authId_;
  }

  /// Validates a START. On Ok the authorization is consumed (single use);
  /// the card stays the session owner until clear().
  StartCheck consume(const char* authId, uint32_t nowMs) {
    if (!active_) return StartCheck::NoAuthorization;
    if (elapsedMoreThan(nowMs, grantedMs_, kValidMs)) {
      active_ = false;
      return StartCheck::Expired;
    }
    if (!authId || strcmp(authId, authId_) != 0) return StartCheck::WrongAuthorization;
    active_ = false;
    return StartCheck::Ok;
  }

  /// True while an unused authorization is waiting and not yet expired.
  bool pending(uint32_t nowMs) const { return active_ && !elapsedMoreThan(nowMs, grantedMs_, kValidMs); }
  bool expired(uint32_t nowMs) const { return active_ && elapsedMoreThan(nowMs, grantedMs_, kValidMs); }

  /// Current authId for telemetry ("" when none is pending).
  const char* authId() const { return active_ ? authId_ : ""; }

  /// Is [uid] the card that owns the current authorization / session?
  bool isOwner(const char* uid) const { return ownerUid_[0] && uid && strcmp(uid, ownerUid_) == 0; }

  /// Return to IDLE / session end: forget authorization and owner.
  void clear() {
    active_ = false;
    authId_[0] = 0;
    ownerUid_[0] = 0;
  }

 private:
  char authId_[12] = {0};
  char ownerUid_[24] = {0};
  uint32_t grantedMs_ = 0;
  bool active_ = false;
};

/// Recently seen command IDs (ring buffer). seen() records the ID and returns
/// true if it was already present (duplicate / replay). Empty IDs are never
/// treated as duplicates (they carry no identity).
class CommandIdCache {
 public:
  static constexpr int kSize = 32;

  bool seen(const char* id) {
    if (!id || !*id) return false;
    for (int i = 0; i < count_; i++)
      if (strcmp(ids_[i], id) == 0) return true;
    strncpy(ids_[head_], id, sizeof(ids_[0]) - 1);
    ids_[head_][sizeof(ids_[0]) - 1] = 0;
    head_ = (head_ + 1) % kSize;
    if (count_ < kSize) count_++;
    return false;
  }

 private:
  char ids_[kSize][40] = {};
  int head_ = 0;
  int count_ = 0;
};
