#pragma once
// Local TFT user interface. Read-only observer of the WallboxController: it
// never commands the controller, the contactor or the relay.
//
// loop() copies a UiModel under the state lock, then calls render() outside
// the lock; the screen is redrawn only when the derived Screen (or its text)
// changes. New screens (e.g. charging power, energy) are added to Screen,
// screenFor() and draw() without touching the controller.

#include <stdint.h>

#include "../config.h"
#include "../types.h"

struct UiModel {
  ChargingState state = ChargingState::Idle;
  RfidState rfid = RfidState::Ready;
  bool grid = true;
  bool readerFault = false;
  bool relayOn = false;  // relay logic state (GPIO12 energized unless relayHwDisabled)
  bool relayHwDisabled = false;  // RELAY_HW_DISABLED build: GPIO12 held LOW always
  float voltageV = NAN;  // NAN = sensor unavailable
  bool noAc = false;      // voltage channel valid but no mains (fw 1.7.1): shown as "No AC", never a value
  float currentA = NAN;
  bool calRequired = false;  // v1.8.0: CT idle floor > 1.0 A -> "calibration required" (below the gate: plain 0.0 A)
  float powerW = NAN;
  float houseA = NAN;        // house total current (NAN = unavailable)
  char lmState[12] = "";     // load management: OK / PAUSED / UNAVAILABLE / DISABLED (no house CT)
  // DEMO_MODE / calibration honesty.
  bool demoMode = false;
  bool currentCalibrated = true;
  float frequencyHz = NAN;
  float energyKwh = 0;
  float costEgp = 0;
  int demoLeftS = -1;        // seconds to the demo auto-stop, -1 = not charging
  char fault[40] = "";       // first blocking fault, for the FAULT screen
  char pairCode[10] = {0};  // remote pairing code being offered ("" = none)
  char user[16] = {0};
  char advisory[32] = {0};   // edge-AI anomaly warning (advisory, "" = none) — Run 3
  char notice[32] = {0};     // Run 6: undervoltage pause / OFFLINE / RECONNECTED ("" = none), shown first
};

enum class Screen : uint8_t {
  Boot,          // splash while the firmware starts
  ScanPrompt,    // "SMART EV WALLBOX" / "Please scan RFID"
  Checking,      // card read, authorization in progress
  Granted,       // "Access Granted" / "Charging Ready"
  Denied,        // "Access Denied" / "Invalid Card"
  ReaderError,   // RFID reader not responding
  NoGrid,        // cards are ignored without grid power
  Pair,          // remote pairing code for the app
  Status,        // any other controller state (charging control is added later)
};

const char* wire(Screen s);
Screen screenFor(const UiModel& m);

// Self-recovery: every kHealthPeriodMs the panel's own status registers are
// read back (0x0A power mode, 0x0B MADCTL) and compared with the values
// captured right after a successful init. A panel that was reset or lost its
// configuration (glitch on RST/5V, loose wire) no longer matches; after
// kHealthFailLimit consecutive mismatches the panel is re-initialized with the
// verified configuration and the current screen is redrawn from the last
// UiModel. A healthy panel is never re-initialized. Recovery only touches the
// display: no ESP32 reset, no controller/RFID/contactor access.
class DisplayUi {
 public:
  static constexpr uint32_t kHealthPeriodMs = 2000;
  static constexpr int kHealthFailLimit = 2;
  static constexpr uint32_t kRetryMinMs = 5000, kRetryMaxMs = 60000;

  bool begin();                       // init panel + boot screen; false if no display build
  void render(const UiModel& m);      // health check + redraw on change only
  Screen current() const { return current_; }

  // Serial console hooks (executed on the next render() call, loop task).
  void requestHealthReport() { reportRequested_ = true; }
  void requestGlitchTest() { glitchRequested_ = true; }  // panel SWRESET: emulates a glitch

 private:
  struct Regs { uint32_t powerMode = 0, madctl = 0; };
  void draw(Screen s, const UiModel& m);
  bool initPanel();                   // init + rotation + baseline capture
  Regs readRegs();
  bool healthy(const Regs& r) const;
  void healthTick(uint32_t now);
  void recover(uint32_t now);

  Screen current_ = Screen::Boot;
  char shownUser_[16] = {0};
  ChargingState shownState_ = ChargingState::Idle;
  bool shownRelay_ = false;
  void drawMeterStrip(const UiModel& m);  // live V / I / P line (partial redraw, max 1 Hz)
  void drawFooter(const UiModel& m);      // RELAY HW DISABLED / DEMO banner
  void drawDemoStrip(const UiModel& m);   // DEMO_MODE measurement strip
  char shownMeter_[80] = {0};
  uint32_t lastMeterMs_ = 0;
  UiModel model_{};                   // last state snapshot, used for redraw after recovery
  bool ready_ = false;                // panel initialized and verified healthy

  Regs baseline_{};
  bool panelOk_ = false;              // last health result
  int fails_ = 0;
  uint32_t nextCheckMs_ = 0;
  uint32_t retryDelayMs_ = kRetryMinMs;
  uint32_t checks_ = 0, recoveries_ = 0, failedRecoveries_ = 0;
  volatile bool reportRequested_ = false;
  volatile bool glitchRequested_ = false;
};
