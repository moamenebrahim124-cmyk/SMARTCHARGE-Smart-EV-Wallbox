#pragma once
// The wallbox state machine: the single authority over the (relay-driven)
// contactor. All inputs — app commands, RFID, grid, measurements — go through
// here; it validates every request against the current state.

#include <functional>

#include "../config.h"
#include "../hal/Interfaces.h"
#include "../metering/MeasurementEngine.h"
#include "../metering/PowerCalculator.h"
#include "AutoResume.h"
#include "CardDirectory.h"
#include "CommLink.h"
#include "LoadManager.h"
#include "StartGuard.h"
#include "SwitchTiming.h"
#include "GridPresence.h"
#include "Records.h"
#include "UndervoltagePolicy.h"
#include "WeldedDetector.h"

struct WallboxConfig {
  char deviceId[16];
  char name[32];
  float currentLimitA;
  float autoStopWh;
  char ct[16];
  float houseLimitA;  // house main limit for load management (NVS "houseLimA")
  UvConfig uv;        // undervoltage policy (NVS "uvStopV", "uvStopS", "uvResV", "uvResS")
};

class WallboxController {
 public:
  WallboxController(MeasurementEngine& m, ContactorController& c, RfidReader& r, PowerSupplyMonitor& ps,
                    CurrentSensor& cs)
      : meter_(m), contactor_(c), rfid_(r), supply_(ps), currentSensor_(cs) {}

  void begin();
  void tick();  // call often from loop()

  // ── Commands (return Reject::None on success) ──
  Reject requestAuthorization();
  Reject cancelAuthorization();
  /// START is accepted only with the authId issued at ACCESS_GRANTED (single use, 60 s).
  Reject startCharging(const char* authId);
  Reject stopCharging();
  Reject pauseCharging();
  Reject resumeCharging();
  Reject clearFaults();
  Reject setConfig(const float* limitA, const float* autoStopWh, const char* ct, const char* name);
  Reject setHouseLimit(float amps);  // saved in NVS
  /// Undervoltage thresholds (saved in NVS). BadRequest (config unchanged) if
  /// invalid, e.g. a stop threshold <= 190 V (VA-Protector trip).
  Reject setUndervoltage(const UvConfig& c);

  // ── Undervoltage policy (Run 6) ──
  const UndervoltagePolicy& undervoltage() const { return uv_; }
  bool pausedByUndervoltage() const { return pausedByUv_; }

  // ── Communication-loss policy (Run 6, core/CommLink.h) ──
  /// Channel states from loop(): local app connected (WebSocket / HTTP polling), cloud online.
  void updateLink(bool appUp, bool cloudUp, uint32_t now);
  const CommLink& link() const { return link_; }
  const OfflineBuffer& offlineBuffer() const { return offline_; }
  bool offlineSyncPending() const { return link_.state() == LinkState::Reconnected; }
  /// The buffered data was delivered (cloud sync / app hello): remote commands enabled again.
  void markLinkSynced();
  /// Gate for REMOTE control commands (app, cloud): Offline while OFFLINE /
  /// RECONNECTED (logged), None otherwise. STOP_CHARGING always passes (Run 7:
  /// it only moves the box to a safe state). Local RFID / serial never use it.
  Reject remoteGate(const char* cmd, const char* id);

  // ── House load management ──
  const LoadManager& loadManager() const { return lm_; }
  const char* loadReason() const { return lmReason_; }  // human-readable, "" when OK
  bool pausedByLoadManager() const { return pausedByLm_; }
  // Seconds of CHARGING left before the DEMO_MODE auto-stop (-1 when not charging).
  int demoSecondsLeft(uint32_t now) const {
    if (!DEMO_MODE || state_ != ChargingState::Charging || prevState_ != ChargingState::Charging) return -1;
    const uint32_t e = now - chargingSinceMs_;
    return e >= cfg::kDemoMaxChargingMs ? 0 : (int)((cfg::kDemoMaxChargingMs - e + 999) / 1000);
  }
  // Bench/sim: replace the house CT reading (amps total), or mark it invalid. NAN = off.
  void setHouseSim(float amps, bool invalid = false) { houseSimA_ = amps; houseSimInvalid_ = invalid; }
  bool houseSimActive() const { return !isnan(houseSimA_) || houseSimInvalid_; }
  // Whether an UNAVAILABLE house reading blocks START / pauses charging. Without
  // a house CT (HOUSE_CT_INSTALLED=0) load management is DISABLED unless the
  // simulated house reading is active; DEMO_MODE never enforces it.
  bool lmEnforced() const { return !DEMO_MODE && (HOUSE_CT_INSTALLED || houseSimActive()); }
  bool lmDisabled() const { return !lmEnforced() && !houseSimActive(); }

  // ── RFID card directory (authorization policy) ──
  // Arms enrollment: the next card presented is added (not authenticated).
  void armEnrollment(const char* label);
  bool enrollmentArmed() const;
  CardDirectory& cards() { return cards_; }
  const char* rfidReaderDescription() const { return rfid_.describe(); }

  // ── State ──
  ChargingState state() const { return state_; }
  RfidState rfidState() const { return rfidState_; }
  const char* authorizedUser() const { return authorizedUser_; }  // "" when nobody is authorized
  const char* authId() const { return guard_.authId(); }          // "" unless a START may be sent
  uint32_t bootId() const { return bootId_; }                      // random per boot (reboot detection)

  /// Duplicate / replayed command ID? Records the ID. Logs the rejection.
  bool isDuplicateCommand(const char* id, const char* cmd);
  void logRejectedCommand(const char* cmd, const char* id, Reject r);
  uint16_t faults() const { return faults_; }
  bool gridAvailable() const { return grid_; }
  /// Coil interlock inputs: time of the newest fully valid measurement window
  /// (0 = none since boot) and whether a simulation / test override is active.
  uint32_t lastValidWindowMs() const { return lastWindowMs_; }
  bool simulationOverrideActive() const { return houseSimActive(); }
  bool backupActive() const { return supply_.onBackup(); }
  const Measurement& measurement() const { return m_; }
  double energyWh() const { return energy_.wh(); }
  const WallboxConfig& config() const { return cfg_; }
  const SessionRecord* activeSession() const { return active_ ? &sessions_[activeIdx_] : nullptr; }
  bool contactorCommanded() const { return contactor_.commanded(); }
  bool contactorClosed() const { return contactor_.feedbackClosed(); }
  bool contactorFault() const { return faults_ & F_CONTACTOR; }

  // History (newest first).
  int sessionCount() const { return sessionCount_; }
  const SessionRecord* sessionAt(int newestIndex) const;
  const SessionRecord* findSession(const char* id) const;
  int eventCount() const { return eventCount_; }
  const EventRecord* eventAt(int newestIndex) const;

  // Outbound notifications (set by the API layer).
  std::function<void(const EventRecord&)> onEvent;
  std::function<void(const char* result, const char* user, const char* maskedUid)> onRfid;

 private:
  uint16_t blockingFaults() const { return faults_ & ~kNonBlockingFaults; }
  Reject preconditions() const;
  void toIdle();
  void openSession();
  uint32_t startedMs_ = 0;  // v1.8.0: time of the last START (card-stop hold-off)
  void endSession(SessionStatus status, ChargingState next);
  void trip();
  void setFault(uint16_t f, bool on);
  void log(const char* kind, Severity sev, const char* fmt, ...);
  void handleScan(const RfidScan& scan);
  void processMeasurement(const Measurement& m);
  void supervise(uint32_t now);
  void updateLoadManagement(const Measurement& m, uint32_t now);
  void autoResume(uint32_t now);
  void loadConfig();
  void saveConfig();

  MeasurementEngine& meter_;
  ContactorController& contactor_;
  RfidReader& rfid_;
  PowerSupplyMonitor& supply_;
  CurrentSensor& currentSensor_;

  WallboxConfig cfg_{};
  ChargingState state_ = ChargingState::Idle;
  RfidState rfidState_ = RfidState::Ready;
  uint16_t faults_ = 0;
  bool grid_ = true;
  GridPresence gridPresence_{true};  // debounced mains presence (2 windows), see core/GridPresence.h
  int voltageRangeVotes_ = 0;  // + windows out of range / - windows in range (debounce)
  Measurement m_;
  uint32_t lastWindowMs_ = 0;      // last VALID window
  uint32_t lastSeenWindowMs_ = 0;  // last window of any kind (valid or not)

  // House load management.
  LoadManager lm_;
  SwitchTiming sw_{cfg::kContactorMinOnMs, cfg::kContactorMinOffMs};  // anti-chatter (min ON / min OFF)
  void syncSwitch(uint32_t now) { sw_.note(contactor_.commanded(), now); }
  bool pausedByLm_ = false;          // session paused by load management (auto-resume)
  bool pausedByUv_ = false;          // session paused by the undervoltage policy (auto-resume)
  UndervoltagePolicy uv_;
  UvState lastUvState_ = UvState::Ok;
  CommLink link_;
  OfflineBuffer offline_;
  bool lastContactorCmd_ = false;    // relay switch bookkeeping for the min interval
  LmState lastLmState_ = LmState::Unavailable;
  char lmReason_[64] = "House CT: no reading yet";
  float houseSimA_ = NAN;            // bench/sim override of the house reading
  ChargingState prevState_ = ChargingState::Idle;
  uint32_t chargingSinceMs_ = 0;    // start of the current CHARGING period
  bool houseSimInvalid_ = false;
  EnergyMeter energy_;
  char authorizedUser_[16] = {0};
  uint32_t authDeadlineMs_ = 0;
  uint32_t authenticatingSinceMs_ = 0;
  RfidScan pendingScan_{};
  uint32_t deniedResetMs_ = 0;
  uint32_t overcurrentSinceMs_ = 0;
  uint32_t noLoadSinceMs_ = 0;
  uint32_t contactorMismatchSinceMs_ = 0;
  WeldedDetector welded_{cfg::kWeldedCurrentA, cfg::kWeldedRaiseMs, cfg::kWeldedSettleMs};
  uint32_t sessionCounter_ = 0;
  CardDirectory cards_;
  StartGuard guard_;
  CommandIdCache cmdIds_;
  uint32_t bootId_ = 0;
  char enrollLabel_[16] = {0};
  uint32_t enrollUntilMs_ = 0;

  SessionRecord sessions_[cfg::kMaxSessions];
  int sessionHead_ = 0;   // next write slot
  int sessionCount_ = 0;
  int activeIdx_ = -1;
  bool active_ = false;

  EventRecord events_[cfg::kMaxEvents];
  int eventHead_ = 0;
  int eventCount_ = 0;
  uint32_t eventCounter_ = 0;
};
