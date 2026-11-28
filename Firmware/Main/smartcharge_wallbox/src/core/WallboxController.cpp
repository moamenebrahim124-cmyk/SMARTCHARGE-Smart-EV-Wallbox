#include "WallboxController.h"

#include <Preferences.h>
#include <stdarg.h>

#include "Elapsed.h"

static Preferences gPrefs;

// ───────────────────────── Setup / persistence ─────────────────────────

void WallboxController::begin() {
  loadConfig();
  currentSensor_.setNominalScale(cfg::ctNominalAPerV(cfg_.ct), cfg_.ct);  // single CT config value (Run 5)
  cards_.begin(rfid_.simulated());
  contactor_.begin();
  rfid_.begin();
  contactor_.command(false);  // always boot with the contactor open
  sw_.boot(millis());         // no coil ON within the min OFF time after a reset
  state_ = ChargingState::Idle;
  guard_.clear();
  bootId_ = esp_random();
  log("INFO", Severity::Info, "Wallbox started (firmware %s).", FW_VERSION);
}

void WallboxController::loadConfig() {
  gPrefs.begin("wallbox", true);
  strlcpy(cfg_.deviceId, gPrefs.getString("id", cfg::kDefaultDeviceId).c_str(), sizeof(cfg_.deviceId));
  strlcpy(cfg_.name, gPrefs.getString("name", cfg::kDefaultName).c_str(), sizeof(cfg_.name));
  cfg_.currentLimitA = gPrefs.getFloat("limitA", cfg::kDefaultCurrentLimitA);
  cfg_.autoStopWh = gPrefs.getFloat("autoStopWh", 0);
  strlcpy(cfg_.ct, gPrefs.getString("ct", cfg::kEvCtDefaultModel).c_str(), sizeof(cfg_.ct));
  if (cfg::ctNominalAPerV(cfg_.ct) <= 0) strlcpy(cfg_.ct, cfg::kEvCtDefaultModel, sizeof(cfg_.ct));  // unsupported -> default
  cfg_.houseLimitA = gPrefs.getFloat("houseLimA", cfg::kDefaultHouseLimitA);
  lm_.setLimit(cfg_.houseLimitA);
  cfg_.uv.stopBelowV = gPrefs.getFloat("uvStopV", cfg::kUvStopBelowV);
  cfg_.uv.stopAfterMs = gPrefs.getUInt("uvStopS", cfg::kUvStopAfterMs / 1000) * 1000u;
  cfg_.uv.resumeAtV = gPrefs.getFloat("uvResV", cfg::kUvResumeAtV);
  cfg_.uv.resumeAfterMs = gPrefs.getUInt("uvResS", cfg::kUvResumeAfterMs / 1000) * 1000u;
  if (UndervoltagePolicy::validate(cfg_.uv)) cfg_.uv = UvConfig();  // invalid NVS values -> defaults (195/10 s, 200/30 s)
  uv_.configure(cfg_.uv);
  sessionCounter_ = gPrefs.getUInt("sessNo", 2400);
  gPrefs.end();
}

void WallboxController::saveConfig() {
  gPrefs.begin("wallbox", false);
  gPrefs.putString("name", cfg_.name);
  gPrefs.putFloat("limitA", cfg_.currentLimitA);
  gPrefs.putFloat("autoStopWh", cfg_.autoStopWh);
  gPrefs.putString("ct", cfg_.ct);
  gPrefs.putFloat("houseLimA", cfg_.houseLimitA);
  gPrefs.putFloat("uvStopV", cfg_.uv.stopBelowV);
  gPrefs.putUInt("uvStopS", cfg_.uv.stopAfterMs / 1000);
  gPrefs.putFloat("uvResV", cfg_.uv.resumeAtV);
  gPrefs.putUInt("uvResS", cfg_.uv.resumeAfterMs / 1000);
  gPrefs.putUInt("sessNo", sessionCounter_);
  gPrefs.end();
}

// ───────────────────────── Commands ─────────────────────────

Reject WallboxController::preconditions() const {
  if (!grid_) return Reject::GridUnavailable;
  if (faults_ & (F_VOLTAGE_SENSOR | F_CURRENT_SENSOR | F_SENSOR_FAULT)) return Reject::SensorFault;
  if (blockingFaults()) return Reject::ActiveFault;
  // Undervoltage policy: no START / resume while the supply is below the stop
  // threshold (or has not yet been >= the resume threshold long enough).
  if (!uv_.chargingAllowed()) return Reject::Undervoltage;
  // House load management: no START / resume unless the house reading is
  // usable and the load leaves room for the EV.
  if (lm_.state() == LmState::Unavailable && lmEnforced()) return Reject::HouseCtUnavailable;
  if (lm_.state() == LmState::Paused) return Reject::HouseLoadHigh;
  return Reject::None;
}

Reject WallboxController::requestAuthorization() {
  if (!grid_) return Reject::GridUnavailable;
  if (blockingFaults()) return Reject::ActiveFault;
  switch (state_) {
    case ChargingState::Idle:
    case ChargingState::Completed:
    case ChargingState::AuthRequired:
      state_ = ChargingState::AuthRequired;
      rfidState_ = (faults_ & F_RFID_READER) ? RfidState::Error : RfidState::Ready;
      authDeadlineMs_ = millis() + cfg::kAuthTimeoutMs;
      return Reject::None;
    case ChargingState::Ready:
      return Reject::None;
    default:
      return Reject::InvalidState;
  }
}

Reject WallboxController::cancelAuthorization() {
  if (state_ == ChargingState::AuthRequired || state_ == ChargingState::Ready || state_ == ChargingState::Authenticating) {
    toIdle();
    return Reject::None;
  }
  return Reject::InvalidState;
}

Reject WallboxController::startCharging(const char* authId) {
  const Reject pre = preconditions();
  if (pre != Reject::None) return pre;
  if (state_ == ChargingState::Paused) return resumeCharging();
  if (state_ != ChargingState::Ready) return Reject::NotAuthorized;
  // Anti-chatter: no coil ON within the minimum OFF time. Rejected BEFORE the
  // authorization is consumed, so the same card grant can START a bit later.
  syncSwitch(millis());
  if (const uint32_t wait = sw_.onBlockedForMs(millis())) {
    log("INFO", Severity::Warning, "START refused: contactor minimum OFF time, %lu s left.", (unsigned long)((wait + 999) / 1000));
    return Reject::MinSwitchInterval;
  }
  // Bound to the current authorization: a START from an earlier flow, a
  // previous session or a replay never matches (single use, 60 s).
  const StartCheck chk = guard_.consume(authId, millis());
  if (chk != StartCheck::Ok) {
    log("INFO", Severity::Warning, "START rejected: %s authorization.",
        chk == StartCheck::Expired ? "expired" : (chk == StartCheck::WrongAuthorization ? "stale or wrong" : "no"));
    if (chk == StartCheck::Expired) toIdle();
    return Reject::StaleAuthorization;
  }
  openSession();
  contactor_.command(true);  // simulated: no GPIO is driven
  state_ = ChargingState::Charging;
  startedMs_ = millis();  // v1.8.0: card-stop hold-off
  log("CHARGING_STARTED", Severity::Success, "Charging started.");
  return Reject::None;
}

Reject WallboxController::stopCharging() {
  if (state_ != ChargingState::Charging && state_ != ChargingState::Paused) return Reject::InvalidState;
  endSession(SessionStatus::StoppedByUser, ChargingState::Completed);
  log("CHARGING_STOPPED", Severity::Info, "Charging stopped from the app.");
  return Reject::None;
}

Reject WallboxController::pauseCharging() {
  if (state_ != ChargingState::Charging) return Reject::InvalidState;
  contactor_.command(false);
  state_ = ChargingState::Paused;
  log("CHARGING_PAUSED", Severity::Info, "Charging paused. Session remains open.");
  return Reject::None;
}

Reject WallboxController::resumeCharging() {
  const Reject pre = preconditions();
  if (pre != Reject::None) return pre;
  if (state_ != ChargingState::Paused) return Reject::InvalidState;
  syncSwitch(millis());
  if (const uint32_t wait = sw_.onBlockedForMs(millis())) {
    log("INFO", Severity::Warning, "RESUME refused: contactor minimum OFF time, %lu s left.", (unsigned long)((wait + 999) / 1000));
    return Reject::MinSwitchInterval;
  }
  contactor_.command(true);
  state_ = ChargingState::Charging;
  log("CHARGING_STARTED", Severity::Success, "Charging resumed.");
  return Reject::None;
}

Reject WallboxController::clearFaults() {
  faults_ &= ~kLatchedFaults;
  if (state_ == ChargingState::Fault && !blockingFaults()) {
    toIdle();
    log("FAULT_CLEARED", Severity::Success, "Faults cleared. Wallbox ready.");
  }
  return blockingFaults() ? Reject::ActiveFault : Reject::None;
}

Reject WallboxController::setHouseLimit(float amps) {
  if (!(amps >= cfg::kMinHouseLimitA && amps <= cfg::kMaxHouseLimitA)) return Reject::BadRequest;
  cfg_.houseLimitA = amps;
  lm_.setLimit(amps);
  saveConfig();
  log("INFO", Severity::Info, "House load limit set to %.0f A (resume below %.0f A).", amps, lm_.resumeBelowA());
  return Reject::None;
}

Reject WallboxController::setUndervoltage(const UvConfig& c) {
  if (const char* why = UndervoltagePolicy::validate(c)) {
    log("INFO", Severity::Warning, "Undervoltage settings rejected: %s.", why);
    return Reject::BadRequest;
  }
  cfg_.uv = c;
  uv_.configure(c);
  saveConfig();
  log("CONFIG_CHANGED", Severity::Info, "Undervoltage: pause below %.0f V for %lu s, resume at >= %.0f V for %lu s.",
      c.stopBelowV, (unsigned long)(c.stopAfterMs / 1000), c.resumeAtV, (unsigned long)(c.resumeAfterMs / 1000));
  return Reject::None;
}

// ───────────────────────── Communication link (Run 6) ─────────────────────────

void WallboxController::updateLink(bool appUp, bool cloudUp, uint32_t now) {
  const bool up[kLinkChannels] = {appUp, cloudUp};
  const LinkState before = link_.state();
  link_.update(up, active_, now);
  const LinkState st = link_.state();
  if (st != before) {
    if (st == LinkState::Offline) {
      if (before == LinkState::Online) offline_.clear();
      offline_.setFirstEventId(eventCounter_ + 1);
      Serial.printf("[link] OFFLINE (%s lost)\n", channelName(link_.lostChannel()));
      log("LINK_LOST", Severity::Warning, "Connection lost (%s). %s Remote commands disabled.", channelName(link_.lostChannel()),
          active_ ? "Charging continues locally." : "Local operation continues.");
    } else if (st == LinkState::Reconnected) {
      Serial.printf("[link] RECONNECTED after %lu s, %d buffered samples, %d ended sessions\n",
                    (unsigned long)(link_.lastOutageMs() / 1000), offline_.count(), offline_.sessionCount());
      log("LINK_RESTORED", Severity::Info, "RECONNECTED after %lu s. Syncing buffered data before remote commands are enabled.",
          (unsigned long)(link_.lastOutageMs() / 1000));
    }
  }
  if (st != LinkState::Online) {
    OfflineSample smp{};
    smp.atMs = now;
    smp.energyWh = (float)energy_.wh();
    smp.voltageDv = isnan(m_.voltageV) ? 0xFFFF : (uint16_t)lroundf(m_.voltageV * 10);
    smp.currentCa = isnan(m_.currentA) ? (int16_t)-32768 : (int16_t)constrain(lroundf(m_.currentA * 100), -32767L, 32767L);
    smp.powerW = isnan(m_.powerW) ? 0xFFFF : (uint16_t)constrain(lroundf(m_.powerW), 0L, 65534L);
    smp.state = (uint8_t)state_;
    smp.flags = (contactor_.commanded() ? 1 : 0) | (uv_.state() == UvState::Undervoltage ? 2 : 0);
    offline_.offer(smp);
  }
}

void WallboxController::markLinkSynced() {
  if (link_.state() != LinkState::Reconnected) return;
  const int n = offline_.count();
  link_.markSynced(millis());
  offline_.clear();
  Serial.printf("[link] ONLINE: %d buffered samples synced, remote commands enabled\n", n);
  log("LINK_RESTORED", Severity::Success, "Buffered data synced (%d samples). Remote commands enabled again.", n);
}

Reject WallboxController::remoteGate(const char* cmd, const char* id) {
  if (link_.remoteCommandAllowed(cmd)) return Reject::None;  // STOP always passes (Run 7)
  logRejectedCommand(cmd, id, Reject::Offline);
  return Reject::Offline;
}

Reject WallboxController::setConfig(const float* limitA, const float* autoStopWh, const char* ct, const char* name) {
  if (ct && *ct && cfg::ctNominalAPerV(ct) <= 0) return Reject::BadRequest;  // e.g. SCT-013-000 (external burden)
  if (limitA) cfg_.currentLimitA = constrain(*limitA, cfg::kMinCurrentLimitA, cfg::kMaxCurrentLimitA);
  if (autoStopWh) cfg_.autoStopWh = max(0.0f, *autoStopWh);
  if (ct && *ct) {
    strlcpy(cfg_.ct, ct, sizeof(cfg_.ct));
    currentSensor_.setNominalScale(cfg::ctNominalAPerV(cfg_.ct), cfg_.ct);
  }
  if (name && *name) strlcpy(cfg_.name, name, sizeof(cfg_.name));
  saveConfig();
  log("CONFIG_CHANGED", Severity::Info, "Wallbox configuration updated.");
  return Reject::None;
}

// ───────────────────────── Internals ─────────────────────────

bool WallboxController::isDuplicateCommand(const char* id, const char* cmd) {
  if (!cmdIds_.seen(id)) return false;
  logRejectedCommand(cmd, id, Reject::Duplicate);
  return true;
}

void WallboxController::logRejectedCommand(const char* cmd, const char* id, Reject r) {
  Serial.printf("[cmd] REJECTED %s id=%s reason=%s\n", cmd ? cmd : "?", id && *id ? id : "-", wire(r));
  if (r == Reject::Duplicate) log("INFO", Severity::Warning, "Duplicate command %s ignored.", cmd ? cmd : "?");
}

void WallboxController::toIdle() {
  guard_.clear();
  authorizedUser_[0] = 0;
  contactor_.command(false);
  if (rfidState_ != RfidState::Error) rfidState_ = RfidState::Ready;
  state_ = ChargingState::Idle;
}

void WallboxController::openSession() {
  activeIdx_ = sessionHead_;
  SessionRecord& s = sessions_[activeIdx_];
  s = SessionRecord();
  snprintf(s.id, sizeof(s.id), "S-%05lu", (unsigned long)++sessionCounter_);
  strlcpy(s.user, authorizedUser_[0] ? authorizedUser_ : "User", sizeof(s.user));
  s.startMs = s.lastProfileMs = millis();
  s.profile[s.nProfile++] = 0;
  active_ = true;
  sessionHead_ = (sessionHead_ + 1) % cfg::kMaxSessions;
  if (sessionCount_ < cfg::kMaxSessions) sessionCount_++;
  energy_.reset();
  saveConfig();  // persists the session counter
}

void WallboxController::endSession(SessionStatus status, ChargingState next) {
  contactor_.command(false);
  if (active_) {
    SessionRecord& s = sessions_[activeIdx_];
    s.ended = true;
    s.endMs = millis();
    s.status = status;
    active_ = false;
    if (link_.state() != LinkState::Online) offline_.noteSessionEnded(s.id);  // synced on reconnect
    log("SESSION_COMPLETED", Severity::Info, "Session %s ended · %.2f kWh delivered.", s.id, s.energyWh / 1000.0);
  }
  authorizedUser_[0] = 0;
  guard_.clear();
  if (rfidState_ != RfidState::Error) rfidState_ = RfidState::Ready;
  state_ = next;
}

void WallboxController::trip() {
  if (active_) {
    endSession(SessionStatus::Fault, ChargingState::Fault);
  } else {
    contactor_.command(false);
    authorizedUser_[0] = 0;
    guard_.clear();
    if (grid_) state_ = ChargingState::Fault;
  }
}

void WallboxController::setFault(uint16_t f, bool on) {
  const bool had = faults_ & f;
  if (on == had) return;
  if (on) {
    faults_ |= f;
    log("FAULT_RAISED", Severity::Critical, "Fault: %s.", wire(static_cast<Fault>(f)));
  } else {
    faults_ &= ~f;
    log("FAULT_CLEARED", Severity::Success, "Fault cleared: %s.", wire(static_cast<Fault>(f)));
  }
}

void WallboxController::log(const char* kind, Severity sev, const char* fmt, ...) {
  EventRecord& e = events_[eventHead_];
  e = EventRecord();
  e.id = ++eventCounter_;
  e.atMs = millis();
  e.kind = kind;
  e.severity = sev;
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(e.msg, sizeof(e.msg), fmt, ap);
  va_end(ap);
  eventHead_ = (eventHead_ + 1) % cfg::kMaxEvents;
  if (eventCount_ < cfg::kMaxEvents) eventCount_++;
  Serial.printf("[event] %s %s: %s\n", wire(sev), kind, e.msg);
  if (onEvent) onEvent(e);
}

const SessionRecord* WallboxController::sessionAt(int i) const {
  if (i < 0 || i >= sessionCount_) return nullptr;
  const int idx = (sessionHead_ - 1 - i + cfg::kMaxSessions) % cfg::kMaxSessions;
  return &sessions_[idx];
}

const SessionRecord* WallboxController::findSession(const char* id) const {
  for (int i = 0; i < sessionCount_; i++) {
    const SessionRecord* s = sessionAt(i);
    if (strcmp(s->id, id) == 0) return s;
  }
  return nullptr;
}

const EventRecord* WallboxController::eventAt(int i) const {
  if (i < 0 || i >= eventCount_) return nullptr;
  return &events_[(eventHead_ - 1 - i + cfg::kMaxEvents) % cfg::kMaxEvents];
}

// ───────────────────────── RFID ─────────────────────────

void WallboxController::armEnrollment(const char* label) {
  strlcpy(enrollLabel_, label && *label ? label : "User", sizeof(enrollLabel_));
  enrollUntilMs_ = millis() + cfg::kEnrollWindowMs;
  Serial.printf("[rfid] enrollment armed for %lu s: present the card to authorize as \"%s\"\n",
                (unsigned long)(cfg::kEnrollWindowMs / 1000), enrollLabel_);
}

bool WallboxController::enrollmentArmed() const {
  return enrollUntilMs_ && (int32_t)(millis() - enrollUntilMs_) < 0;
}

static void maskUid(const char* uid, char* out, size_t n) {
  const size_t len = strlen(uid);
  snprintf(out, n, "•• %s", len > 5 ? uid + len - 5 : uid);
}

void WallboxController::handleScan(const RfidScan& scan) {
  char masked[24];
  maskUid(scan.uid, masked, sizeof(masked));
  if (enrollmentArmed()) {
    enrollUntilMs_ = 0;
    if (cards_.add(scan.uid, enrollLabel_)) {
      log("CONFIG_CHANGED", Severity::Success, "Card %s enrolled for %s.", masked, enrollLabel_);
    } else {
      log("INFO", Severity::Warning, "Card %s not enrolled (already authorized or directory full).", masked);
    }
    return;  // enrollment never authenticates
  }
  if (!grid_) {
    Serial.printf("[rfid] card %s ignored: grid unavailable\n", masked);
    return;  // reader works, but no charging possible
  }
  if (faults_ & F_RFID_READER) {
    if (onRfid) onRfid("READER_ERROR", nullptr, nullptr);
    return;
  }
  // Local stop without the app: the card that started the session stops it.
  if (state_ == ChargingState::Charging || state_ == ChargingState::Paused) {
    // v1.8.0: one physical tap can be read twice (the card is still on the reader when the
    // 1.2 s verification ends). A stop tap within kCardStopHoldoffMs of START is ignored.
    if (state_ == ChargingState::Charging && !elapsedMoreThan(millis(), startedMs_, cfg::kCardStopHoldoffMs)) {
      Serial.printf("[rfid] card %s ignored: stop hold-off (%lu ms after START)\n", masked, (unsigned long)cfg::kCardStopHoldoffMs);
      return;
    }
    if (guard_.isOwner(scan.uid)) {
      char user[16];
      strlcpy(user, authorizedUser_[0] ? authorizedUser_ : "User", sizeof(user));
      endSession(SessionStatus::StoppedByUser, ChargingState::Completed);
      log("CHARGING_STOPPED", Severity::Info, "Charging stopped by card (%s).", user);
    } else {
      Serial.printf("[rfid] card %s ignored: the session belongs to another card\n", masked);
      log("INFO", Severity::Warning, "Card %s ignored: charging session belongs to another card.", masked);
    }
    return;
  }
#if DEMO_MODE
  // v1.8.0 no-load test: the granted card tapped again in READY retries START (e.g. after a
  // MIN_SWITCH_INTERVAL refusal) through the same startCharging() checks.
  if (state_ == ChargingState::Ready && guard_.isOwner(scan.uid)) {
    char id[40];
    strlcpy(id, guard_.authId(), sizeof(id));
    const Reject r = startCharging(id);
    if (r != Reject::None) log("INFO", Severity::Warning, "Card START refused: %s.", wire(r));
    return;
  }
#endif
  if (state_ != ChargingState::Idle && state_ != ChargingState::AuthRequired && state_ != ChargingState::Completed) {
    Serial.printf("[rfid] card %s ignored in state %s\n", masked, wire(state_));
    return;
  }
  pendingScan_ = scan;
  state_ = ChargingState::Authenticating;
  rfidState_ = RfidState::Ready;
  authenticatingSinceMs_ = millis();
}

// ───────────────────────── Main tick ─────────────────────────

void WallboxController::tick() {
  const uint32_t now = millis();

  // RFID reader.
  setFault(F_RFID_READER, !rfid_.healthy());
  if (faults_ & F_RFID_READER) rfidState_ = RfidState::Error;
  else if (rfidState_ == RfidState::Error) rfidState_ = RfidState::Ready;
  RfidScan scan;
  if (rfid_.poll(scan)) handleScan(scan);

  // Card validation completes after a short, realistic delay.
  // Signed check: the scan above may set authenticatingSinceMs_ = millis() > now.
  if (state_ == ChargingState::Authenticating && !elapsedMoreThan(now, authenticatingSinceMs_, 1200)) {
    // still verifying
  } else if (state_ == ChargingState::Authenticating) {
    char masked[24];
    maskUid(pendingScan_.uid, masked, sizeof(masked));
    const char* user = cards_.find(pendingScan_.uid);
    if (user) {
      strlcpy(authorizedUser_, user, sizeof(authorizedUser_));
      rfidState_ = RfidState::Authenticated;
      state_ = ChargingState::Ready;
      const char* grantId = guard_.grant(now, esp_random(), pendingScan_.uid);
      authDeadlineMs_ = now + StartGuard::kValidMs;  // START window: 60 s, then back to IDLE
      if (onRfid) onRfid("ACCEPTED", user, masked);
      log("RFID_ACCEPTED", Severity::Success, "Card verified (%s).", user);
#if DEMO_MODE
      // v1.8.0 no-load contactor test: the card tap itself starts (owner spec "RFID tap -> relay ON").
      // Same path as an app START: preconditions, minimum OFF time, single-use grant, coil interlock.
      char id[40];
      strlcpy(id, grantId ? grantId : "", sizeof(id));
      const Reject r = startCharging(id);
      if (r != Reject::None) log("INFO", Severity::Warning, "Card START refused: %s.", wire(r));
#else
      (void)grantId;
#endif
    } else {
      rfidState_ = RfidState::Denied;
      state_ = ChargingState::AuthRequired;
      authDeadlineMs_ = now + cfg::kAuthTimeoutMs;
      deniedResetMs_ = now + 4000;
      if (onRfid) onRfid("DENIED", nullptr, masked);
      log("RFID_DENIED", Severity::Warning, "Unrecognised card presented.");
    }
  }
  if (rfidState_ == RfidState::Denied && deniedResetMs_ && (int32_t)(now - deniedResetMs_) > 0) {
    rfidState_ = RfidState::Ready;
    deniedResetMs_ = 0;
  }
  if ((state_ == ChargingState::AuthRequired || state_ == ChargingState::Ready) && (int32_t)(now - authDeadlineMs_) > 0) {
    toIdle();
    log("INFO", Severity::Info, "Authorization expired. Tap your card again to charge.");
  }

  // Measurements (new window?).
  const Measurement m = meter_.latest();
  if (m.atMs != 0 && m.atMs != lastSeenWindowMs_) {
    lastSeenWindowMs_ = m.atMs;
    // Sustained implausible data → SENSOR_FAULT (blocking: relay OFF). The
    // engine debounces raise and clear.
    if (m.sensorFault && !(faults_ & F_SENSOR_FAULT))
      log("FAULT_RAISED", Severity::Critical, "Sensor data implausible (%s). Charging blocked.",
          m.invalidReason[0] ? m.invalidReason : "sustained");
    setFault(F_SENSOR_FAULT, m.sensorFault);
    // Per-channel sensor faults (F6, 2026-11-17): debounced in the engine for
    // real sensors (sustained invalid data on that channel), immediate for the
    // simulated sensors. Both block charging (canStart → SENSOR_FAULT).
    if (m.voltageFault && !(faults_ & F_VOLTAGE_SENSOR))
      log("FAULT_RAISED", Severity::Critical, "Voltage sensor data invalid (%s).", m.invalidReason[0] ? m.invalidReason : "sustained");
    if (m.currentFault && !(faults_ & F_CURRENT_SENSOR))
      log("FAULT_RAISED", Severity::Critical, "Current sensor data invalid (%s).", m.invalidReason[0] ? m.invalidReason : "sustained");
    setFault(F_VOLTAGE_SENSOR, m.voltageFault);
    setFault(F_CURRENT_SENSOR, m.currentFault);
    // An invalid CHANNEL carries no value (NAN) and feeds no protection that
    // depends on it; the other channel stays visible and keeps feeding its own
    // protection (e.g. overcurrent keeps working when only the voltage channel
    // is bad). Power / energy and the stale-measurement timer need BOTH
    // channels valid (windowValid), exactly as before.
    updateLoadManagement(m, m.atMs);
#if RELAY_LIVE
    // Relay-live builds (DEMO / commissioned): any invalid window (an installed
    // channel invalid) while the coil is commanded ON ends the session at once.
    if (!m.supervisionValid && contactor_.commanded()) {
      log("FAULT_RAISED", Severity::Critical, "Invalid measurement (%s) while energized. Relay OFF.", m.invalidReason);
      if (active_) endSession(SessionStatus::Fault, ChargingState::Fault); else contactor_.command(false);
    }
#endif
    if (m.voltageValid || m.currentValid) {
      processMeasurement(m);
    } else {
      // Never keep showing the last valid values as current: report unavailable.
      m_.voltageV = m_.currentA = m_.powerW = m_.frequencyHz = m_.powerFactor = NAN;
      m_.houseCurrentA = m_.housePowerW = NAN;
      m_.voltageValid = m_.currentValid = m_.houseCurrentValid = false;
      m_.windowValid = false;
      m_.voltageState = m.voltageState;
      m_.currentState = m.currentState;
      m_.voltageFault = m.voltageFault;
      m_.currentFault = m.currentFault;
      m_.sensorFault = m.sensorFault;
      strlcpy(m_.invalidReason, m.invalidReason, sizeof(m_.invalidReason));
    }
  }

  supervise(now);
}

void WallboxController::processMeasurement(const Measurement& m) {
  // dt and the stale-measurement timer only advance on fully valid windows
  // (both channels), as before the per-channel change.
  // Without a voltage sensor the current channel alone keeps supervision alive
  // (power / energy stay unavailable: powerW is NAN).
  uint32_t dt = 0;
  if (m.supervisionValid) {
    dt = lastWindowMs_ ? m.atMs - lastWindowMs_ : 0;
    lastWindowMs_ = m.atMs;
  }
  m_ = m;

  // Grid presence from the voltage channel (debounced over 2 windows).
  // Without a valid voltage reading the grid state is unknown → keep it.
  if (m.voltageValid) {
    // m.gridPresent is true only for real mains (fw 1.7.1 mains check), never for noise.
    const GridEvent ge = gridPresence_.update(m.gridPresent);
    if (ge == GridEvent::Lost) {
      grid_ = false;
      if (active_) endSession(SessionStatus::GridLoss, ChargingState::GridOff);
      contactor_.command(false);  // coil loses supply anyway
      authorizedUser_[0] = 0;
      guard_.clear();
      if (rfidState_ != RfidState::Error) rfidState_ = RfidState::Ready;
      state_ = ChargingState::GridOff;
      log("GRID_LOST", Severity::Critical, DEMO_MODE ? "Mains not present. Contactor coil OFF." : "Household grid power lost. EV charging stopped.");
      log("INFO", Severity::Warning, DEMO_MODE ? "Electronics running without mains. Contactor open." : "Electronics backup active. EV outlet de-energized.");
    } else if (ge == GridEvent::Restored) {
      grid_ = true;
      state_ = blockingFaults() ? ChargingState::Fault : ChargingState::Idle;
      log("GRID_RESTORED", Severity::Success,
          "Grid power restored. Wallbox ready - charging does not resume automatically.");
    }
  }

  // Overvoltage (unchanged): above kVoltageMaxV, debounced over
  // kVoltageRangeWindows windows to raise and to clear. Only judged while the
  // grid is present (grid loss has its own handling). Blocking fault: trips an
  // active session; clears automatically once the voltage is back in range.
  // Undervoltage is NOT a fault any more (Run 6): see the UV policy below.
  if (m.voltageValid && m.gridPresent && grid_) {
    const bool bad = m.voltageV > cfg::kVoltageMaxV;
    const int n = (RELAY_LIVE && contactor_.commanded()) ? 1 : cfg::kVoltageRangeWindows;
    voltageRangeVotes_ = bad ? max(1, voltageRangeVotes_ + 1) : min(-1, voltageRangeVotes_ - 1);
    if (bad && voltageRangeVotes_ >= n && !(faults_ & F_VOLTAGE_OUT_OF_RANGE)) {
      log("FAULT_RAISED", Severity::Critical, "Supply voltage %.0f V above %.0f V.", m.voltageV, cfg::kVoltageMaxV);
      setFault(F_VOLTAGE_OUT_OF_RANGE, true);
    } else if (!bad && voltageRangeVotes_ <= -n && (faults_ & F_VOLTAGE_OUT_OF_RANGE)) {
      setFault(F_VOLTAGE_OUT_OF_RANGE, false);
    }
    voltageRangeVotes_ = max(-n, min(n, voltageRangeVotes_));
  }

  // Undervoltage policy (Run 6): < stop threshold for stopAfterMs continuously
  // -> PAUSE (relay OFF, session stays open); resume only via autoResume().
  // Only judged while the grid is present (below 150 V is grid loss).
  uv_.update(m.voltageValid && m.gridPresent && grid_, m.voltageV, m.atMs);
  if (uv_.state() != lastUvState_) {
    lastUvState_ = uv_.state();
    if (uv_.state() == UvState::Undervoltage)
      log("INFO", Severity::Warning, "Undervoltage: supply below %.0f V for %lu s (%.0f V). Charging not allowed.",
          cfg_.uv.stopBelowV, (unsigned long)(cfg_.uv.stopAfterMs / 1000), m.voltageV);
    else
      log("INFO", Severity::Success, "Supply voltage >= %.0f V for %lu s. Undervoltage cleared.", cfg_.uv.resumeAtV,
          (unsigned long)(cfg_.uv.resumeAfterMs / 1000));
  }
  if (uv_.state() == UvState::Undervoltage && state_ == ChargingState::Charging) {
    contactor_.command(false);
    state_ = ChargingState::Paused;
    pausedByUv_ = true;
    log("CHARGING_PAUSED", Severity::Warning, "Charging paused: undervoltage (%.0f V). Resumes automatically at >= %.0f V for %lu s.",
        m.voltageV, cfg_.uv.resumeAtV, (unsigned long)(cfg_.uv.resumeAfterMs / 1000));
  }

  // Energy + session statistics (only real delivered power counts).
  const bool energized = contactor_.feedbackClosed() && grid_;
  if (energized && !isnan(m.powerW) && dt > 0 && dt < 2000) energy_.add(m.powerW, dt);
  if (active_) {
    SessionRecord& s = sessions_[activeIdx_];
    s.energyWh = energy_.wh();
    if (energized) {
      if (!isnan(m.powerW) && m.powerW > s.peakW) s.peakW = m.powerW;
      if (!isnan(m.voltageV)) { s.sumV += m.voltageV; s.nV++; }
      if (!isnan(m.currentA)) { s.sumI += m.currentA; s.nI++; }
      if (!isnan(m.powerFactor)) { s.sumPf += m.powerFactor; s.nPf++; }
      if (!isnan(m.frequencyHz)) { s.sumF += m.frequencyHz; s.nF++; }
    }
    if (m.atMs - s.lastProfileMs >= s.profileStepS * 1000u) {
      s.lastProfileMs = m.atMs;
      if (s.nProfile >= cfg::kMaxProfilePoints) {  // decimate: halve resolution
        for (int k = 0; k < cfg::kMaxProfilePoints / 2; k++) s.profile[k] = s.profile[2 * k];
        s.nProfile = cfg::kMaxProfilePoints / 2;
        s.profileStepS *= 2;
      }
      s.profile[s.nProfile++] = energized && !isnan(m.powerW) ? m.powerW : 0;
    }
  }
}

void WallboxController::updateLoadManagement(const Measurement& m, uint32_t now) {
  // Relay switch bookkeeping (every ON/OFF path of the controller).
  const bool cmd = contactor_.commanded();
  if (cmd != lastContactorCmd_) {
    lastContactorCmd_ = cmd;
    lm_.noteSwitch(now);
  }
  syncSwitch(now);

  // House reading: simulation override, else the house CT channel.
  const bool sim = houseSimActive();
  const bool valid = sim ? !houseSimInvalid_ : (m.supervisionValid && m.houseCurrentValid && !isnan(m.houseCurrentA));
  const float houseA = sim ? (houseSimInvalid_ ? NAN : houseSimA_) : m.houseCurrentA;
  lm_.update(valid, houseA, now);

  const LmState st = lm_.state();
  switch (st) {
    case LmState::Ok: lmReason_[0] = 0; break;
    case LmState::Paused:
      snprintf(lmReason_, sizeof(lmReason_), "House %.1f A > limit %.0f A (resume < %.0f A for 60 s)", lm_.houseA(),
               cfg_.houseLimitA, lm_.resumeBelowA());
      break;
    case LmState::Unavailable:
      snprintf(lmReason_, sizeof(lmReason_), "House CT %s",
               sim ? "invalid (simulated)"
                   : (!HOUSE_CT_INSTALLED ? "not installed - load management DISABLED (no house sensor)"
                                          : (DEMO_MODE ? "not installed" : (m.windowValid ? "not available" : "reading invalid"))));
      break;
  }
  if (st != lastLmState_) {
    lastLmState_ = st;
    log("LOAD_MANAGEMENT", st == LmState::Ok ? Severity::Success : Severity::Warning, "Load management %s%s%s.",
        wire(st), lmReason_[0] ? ": " : "", lmReason_);
  }

  // Act: pause (a load-management pause is NOT protective: it waits for the
  // contactor minimum ON time; every protective OFF elsewhere is immediate) ...
  if (st != LmState::Ok && !(st == LmState::Unavailable && !lmEnforced()) && state_ == ChargingState::Charging &&
      sw_.autoOffBlockedForMs(now) == 0) {
    contactor_.command(false);
    state_ = ChargingState::Paused;
    pausedByLm_ = true;
    log("CHARGING_PAUSED", Severity::Warning, "Charging paused by load management: %s.", lmReason_);
    return;
  }
  // ... resume automatically only through the common gate.
  autoResume(now);
}

// The ONE automatic-resume path (load management and undervoltage pauses):
// every automatic cause cleared + preconditions + minimum relay switch interval.
void WallboxController::autoResume(uint32_t now) {
  AutoResumeInputs in;
  in.paused = state_ == ChargingState::Paused;
  in.pausedByLm = pausedByLm_;
  in.pausedByUv = pausedByUv_;
  const LmState st = lm_.state();
  in.lmOk = st == LmState::Ok || (st == LmState::Unavailable && !lmEnforced());
  in.uvOk = uv_.chargingAllowed();
  in.minSwitchElapsed = lm_.msUntilSwitchAllowed(now) == 0 && sw_.onBlockedForMs(now) == 0;
  in.preconditionsOk = in.paused && preconditions() == Reject::None;
  if (autoResumeAllowed(in)) {
    const bool byUv = pausedByUv_;
    contactor_.command(true);
    state_ = ChargingState::Charging;
    pausedByLm_ = pausedByUv_ = false;
    if (byUv) log("CHARGING_STARTED", Severity::Success, "Charging resumed automatically: supply voltage back to normal.");
    else log("CHARGING_STARTED", Severity::Success, "Charging resumed by load management (house %.1f A).", lm_.houseA());
  }
  if (state_ != ChargingState::Paused) pausedByLm_ = pausedByUv_ = false;
}

void WallboxController::supervise(uint32_t now) {
  if (state_ == ChargingState::Charging && prevState_ != ChargingState::Charging) chargingSinceMs_ = now;
  prevState_ = state_;
#if MAINS_COMMISSIONED
  // Clean session limit (24 h), well before the coil interlock's hard backstop.
  if (state_ == ChargingState::Charging && now - chargingSinceMs_ >= cfg::kCommissionedMaxSessionMs) {
    endSession(SessionStatus::AutoStopped, ChargingState::Completed);
    log("CHARGING_STOPPED", Severity::Info, "Maximum session time %lu h reached. Contactor OFF.",
        (unsigned long)(cfg::kCommissionedMaxSessionMs / 3600000UL));
    return;
  }
#endif
#if DEMO_MODE
  if (state_ == ChargingState::Charging && now - chargingSinceMs_ >= cfg::kDemoMaxChargingMs) {
    endSession(SessionStatus::AutoStopped, ChargingState::Completed);
    log("CHARGING_STOPPED", Severity::Info, "Test auto-stop after %lu s. Relay OFF.", (unsigned long)(cfg::kDemoMaxChargingMs / 1000));
    return;
  }
#endif
  // Contactor feedback must follow the command — but only while the grid is
  // actually present in the latest window. On grid loss the coil drops out
  // before the (debounced) grid-loss decision; that is not a contactor fault.
  const bool gridNow = m_.voltageValid ? m_.gridPresent : grid_;
  const bool mismatch = grid_ && gridNow && contactor_.commanded() != contactor_.feedbackClosed();
  if (!mismatch) contactorMismatchSinceMs_ = 0;
  else if (!contactorMismatchSinceMs_) contactorMismatchSinceMs_ = now;
  if (contactorMismatchSinceMs_ && now - contactorMismatchSinceMs_ > cfg::kContactorFeedbackMs) setFault(F_CONTACTOR, true);
  if (!mismatch && (faults_ & F_CONTACTOR) && !contactor_.commanded()) setFault(F_CONTACTOR, false);

  // Stale measurements while the contactor is commanded closed: grid loss,
  // overcurrent etc. would go unnoticed — trip (latched INVALID_MEASUREMENT).
  if (contactor_.commanded() && lastWindowMs_ && now - lastWindowMs_ > cfg::kMeasurementStaleMs &&
      !(faults_ & F_INVALID_MEASUREMENT)) {
    log("FAULT_RAISED", Severity::Critical, "No valid measurement for %lu ms while energized. Charging stopped.",
        (unsigned long)(now - lastWindowMs_));
    setFault(F_INVALID_MEASUREMENT, true);
  }

  // Welded contactor: current while the contactor is commanded OPEN. The relay
  // is already off; the fault blocks START and asks for inspection (latched).
  const float weldThr = WeldedDetector::effectiveThreshold(cfg::kWeldedCurrentA, meter_.currentCutoffA());
  // v1.8.0: fault detection on the RAW path (broadband window RMS), never on the filtered / gated value.
  const float iFault = isnan(m_.currentRawA) ? m_.currentA : m_.currentRawA;
  if (welded_.update(now, contactor_.commanded(), m_.currentValid, iFault, weldThr) &&
      !(faults_ & F_CONTACTOR_WELDED)) {
    contactor_.command(false);
    log("FAULT_RAISED", Severity::Critical,
        "%.1f A for %lu s with the contactor commanded OPEN: possible welded contactor. Switch off the RCCB and inspect.",
        iFault, (unsigned long)(cfg::kWeldedRaiseMs / 1000));
    setFault(F_CONTACTOR_WELDED, true);
  }

  // Any blocking fault ends an active session / blocks the wallbox.
  if (blockingFaults()) {
    if (state_ == ChargingState::Charging || state_ == ChargingState::Paused || state_ == ChargingState::Ready ||
        state_ == ChargingState::AuthRequired || state_ == ChargingState::Idle || state_ == ChargingState::Completed) {
      if (grid_) trip();
    }
    return;
  }
  if (state_ == ChargingState::Fault && grid_) {
    toIdle();
    log("FAULT_CLEARED", Severity::Success, "All faults cleared. Wallbox ready.");
    return;
  }

  if (state_ != ChargingState::Charging) {
    overcurrentSinceMs_ = noLoadSinceMs_ = 0;
    return;
  }
  const float i = isnan(m_.currentA) ? 0 : m_.currentA;
  // v1.8.0: overcurrent on the RAW broadband RMS (>= the filtered value; never hidden by the gate).
  const float iRaw = isnan(m_.currentRawA) ? i : m_.currentRawA;

  // Software overcurrent cutoff (NOT a certified protective device).
  if (iRaw > cfg_.currentLimitA + cfg::kOvercurrentMarginA) {
    if (!overcurrentSinceMs_) overcurrentSinceMs_ = now;
    if (now - overcurrentSinceMs_ > cfg::kOvercurrentTripMs) {
      setFault(F_OVERCURRENT, true);
      log("FAULT_RAISED", Severity::Critical, "Current exceeded the %.0f A limit. Charging stopped.", cfg_.currentLimitA);
      trip();
      return;
    }
  } else {
    overcurrentSinceMs_ = 0;
  }

  // Vehicle stopped drawing current → session complete. Not in the v1.8.0 no-load test build
  // (DEMO_MODE): outputs 2/4 are empty, so no current can ever flow; the card stop and the
  // 60 s auto-stop (+ 65 s coil hard limit) end the test instead.
  if (!DEMO_MODE && i < cfg::kNoLoadCurrentA) {
    if (!noLoadSinceMs_) noLoadSinceMs_ = now;
    if (now - noLoadSinceMs_ > cfg::kNoLoadCompleteMs) {
      endSession(SessionStatus::Completed, ChargingState::Completed);
      log("CHARGING_STOPPED", Severity::Success, "Vehicle finished charging.");
      return;
    }
  } else {
    noLoadSinceMs_ = 0;
  }

  if (cfg_.autoStopWh > 0 && energy_.wh() >= cfg_.autoStopWh) {
    endSession(SessionStatus::AutoStopped, ChargingState::Completed);
    log("CHARGING_STOPPED", Severity::Success, "Energy target reached. Charging stopped.");
  }
}
