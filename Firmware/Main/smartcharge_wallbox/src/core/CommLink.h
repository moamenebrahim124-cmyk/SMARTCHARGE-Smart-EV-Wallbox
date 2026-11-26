#pragma once
// Communication-loss policy (Run 6, user-confirmed 2026-10-27) — pure C++ (no
// Arduino), host-testable.
//
// Policy:
//   * Losing Wi-Fi / the backend / the app link NEVER stops a session: charging
//     continues locally with every local protection active (state machine,
//     over/undervoltage, overcurrent, RFID stop, emergency stop / faults).
//   * While OFFLINE (and RECONNECTED until the buffer is synced) every REMOTE
//     control command (app WebSocket/HTTP, cloud) is rejected with OFFLINE —
//     START, resume and configuration/control changes. Read-only GET commands
//     stay allowed. Local RFID and the serial console are not remote and always
//     work.
//   * STOP is ALWAYS accepted, from every source and also while OFFLINE /
//     RECONNECTED (Run 7): it only moves the box to a safe state.
//   * Telemetry samples are buffered in RAM during the outage (OfflineBuffer);
//     ended sessions and events stay in the controller's existing RAM rings.
//   * Reconnect: state RECONNECTED → the buffer is delivered (cloud sync, app
//     hello/WebSocket) → markSynced() → ONLINE: remote commands enabled again.
//
// Channels (control paths to the user): the local app (WebSocket client or
// HTTP polling) and the cloud relay. Each is "expected" once it has been up.
// OFFLINE = every expected channel down for lossGraceMs (Wi-Fi loss takes both
// down; backend loss with the app still on the LAN does not — the app can still
// control locally; phone away from home with the cloud up does not either). A
// channel down for forgetMs while no session is active is no longer expected
// (e.g. the app was closed, the box moved to AP-only operation).

#include <stdint.h>
#include <string.h>

enum class LinkState : uint8_t { Online, Offline, Reconnected };

inline const char* wire(LinkState s) {
  switch (s) {
    case LinkState::Online: return "ONLINE";
    case LinkState::Offline: return "OFFLINE";
    case LinkState::Reconnected: return "RECONNECTED";
  }
  return "OFFLINE";
}

// Run 7: commands that only move the box to a safe state and therefore pass the
// comm-loss gate in every link state. Protocol name and REST route.
inline bool isSafeStopCommand(const char* cmd) {
  return cmd && (!strcmp(cmd, "STOP_CHARGING") || !strcmp(cmd, "/api/charging/stop"));
}

enum LinkChannel : uint8_t { kChApp = 0, kChCloud = 1, kLinkChannels = 2 };

inline const char* channelName(int c) {
  switch (c) {
    case kChApp: return "app";
    case kChCloud: return "cloud";
  }
  return "?";
}

struct CommLinkConfig {
  uint32_t lossGraceMs = 15000;   // > one cloud sync retry (2 s backoff + 8 s timeout)
  uint32_t forgetMs = 300000;     // 5 min without a session
};

class CommLink {
 public:
  explicit CommLink(const CommLinkConfig& c = CommLinkConfig()) : c_(c) {}

  /// Current up/down of every channel. Call once per loop / tick.
  void update(const bool up[kLinkChannels], bool sessionActive, uint32_t now) {
    int expectedN = 0, lostN = 0;
    for (int k = 0; k < kLinkChannels; k++) {
      if (up[k]) {
        expected_[k] = true;
        downSince_[k] = kNone;
        expectedN++;
        continue;
      }
      if (!expected_[k]) continue;
      if (downSince_[k] == kNone) downSince_[k] = now;
      const uint32_t down = now - downSince_[k];
      if (!sessionActive && down >= c_.forgetMs) {
        expected_[k] = false;  // no longer expected (see header)
        downSince_[k] = kNone;
        continue;
      }
      expectedN++;
      if (down >= c_.lossGraceMs) {
        lostN++;
        lostChannel_ = k;
      }
    }
    const bool lost = expectedN > 0 && lostN == expectedN;  // no control path left
    if (lost && state_ != LinkState::Offline) {
      state_ = LinkState::Offline;
      sinceMs_ = now;
      outages_++;
    } else if (!lost && state_ == LinkState::Offline) {
      state_ = LinkState::Reconnected;
      lastOutageMs_ = now - sinceMs_;
      sinceMs_ = now;
    }
  }

  /// The buffered data was delivered to the app / backend.
  void markSynced(uint32_t now) {
    if (state_ != LinkState::Reconnected) return;
    state_ = LinkState::Online;
    sinceMs_ = now;
    syncs_++;
  }

  LinkState state() const { return state_; }
  bool remoteCommandsAllowed() const { return state_ == LinkState::Online; }
  /// Gate for one remote command: everything while ONLINE, only STOP otherwise.
  bool remoteCommandAllowed(const char* cmd) const { return remoteCommandsAllowed() || isSafeStopCommand(cmd); }
  bool expected(int ch) const { return expected_[ch]; }
  int lostChannel() const { return lostChannel_; }
  uint32_t sinceMs() const { return sinceMs_; }
  uint32_t outages() const { return outages_; }
  uint32_t syncs() const { return syncs_; }
  uint32_t lastOutageMs() const { return lastOutageMs_; }
  const CommLinkConfig& config() const { return c_; }

 private:
  static constexpr uint32_t kNone = 0xFFFFFFFFu;
  CommLinkConfig c_;
  LinkState state_ = LinkState::Online;
  bool expected_[kLinkChannels] = {false, false};
  uint32_t downSince_[kLinkChannels] = {kNone, kNone};
  int lostChannel_ = -1;
  uint32_t sinceMs_ = 0;
  uint32_t outages_ = 0, syncs_ = 0;
  uint32_t lastOutageMs_ = 0;
};

// Telemetry samples recorded while OFFLINE / RECONNECTED (RAM only; a power
// loss reboots the ESP32 and ends the session anyway). 16 bytes per sample.
// Full buffer: every second sample is dropped and the spacing doubles, so the
// whole outage stays covered at a lower resolution.
struct OfflineSample {
  uint32_t atMs;      // millis() of the sample
  float energyWh;     // session energy
  uint16_t voltageDv; // V × 10, 0xFFFF = n/a
  int16_t currentCa;  // A × 100, -32768 = n/a
  uint16_t powerW;    // W, 0xFFFF = n/a
  uint8_t state;      // ChargingState
  uint8_t flags;      // bit0 contactor commanded, bit1 undervoltage
};
static_assert(sizeof(OfflineSample) == 16, "OfflineSample must stay 16 bytes");

class OfflineBuffer {
 public:
  static constexpr int kCapacity = 120;                 // 120 × 16 B = 1,920 B RAM
  static constexpr uint32_t kBaseIntervalMs = 15000;    // 120 × 15 s = 30 min at full resolution
  static constexpr int kMaxEndedSessions = 8;

  void clear() {
    n_ = 0;
    intervalMs_ = kBaseIntervalMs;
    lastMs_ = 0;
    have_ = false;
    nSessions_ = 0;
    dropped_ = 0;
    firstEventId_ = 0;
  }

  /// Offer a sample; kept if the spacing has elapsed since the last kept one.
  bool offer(const OfflineSample& s) {
    if (have_ && s.atMs - lastMs_ < intervalMs_) return false;
    if (n_ == kCapacity) {
      for (int k = 0; k < kCapacity / 2; k++) buf_[k] = buf_[2 * k];
      n_ = kCapacity / 2;
      intervalMs_ *= 2;
      dropped_ += kCapacity / 2;
    }
    buf_[n_++] = s;
    lastMs_ = s.atMs;
    have_ = true;
    return true;
  }

  void noteSessionEnded(const char* id) {
    if (nSessions_ < kMaxEndedSessions) {
      strncpy(sessions_[nSessions_], id, sizeof(sessions_[0]) - 1);
      sessions_[nSessions_][sizeof(sessions_[0]) - 1] = 0;
      nSessions_++;
    }
  }
  void setFirstEventId(uint32_t id) { if (!firstEventId_) firstEventId_ = id; }

  int count() const { return n_; }
  const OfflineSample& at(int i) const { return buf_[i]; }
  uint32_t intervalMs() const { return intervalMs_; }
  uint32_t dropped() const { return dropped_; }
  int sessionCount() const { return nSessions_; }
  const char* sessionId(int i) const { return sessions_[i]; }
  uint32_t firstEventId() const { return firstEventId_; }
  bool empty() const { return n_ == 0 && nSessions_ == 0 && !firstEventId_; }
  static constexpr int bytes() { return kCapacity * (int)sizeof(OfflineSample); }

 private:
  OfflineSample buf_[kCapacity];
  int n_ = 0;
  uint32_t intervalMs_ = kBaseIntervalMs;
  uint32_t lastMs_ = 0;
  bool have_ = false;
  uint32_t dropped_ = 0;
  char sessions_[kMaxEndedSessions][12] = {};
  int nSessions_ = 0;
  uint32_t firstEventId_ = 0;
};
