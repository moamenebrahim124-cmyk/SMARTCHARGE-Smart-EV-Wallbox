#include "DisplayUi.h"
#include "../util/QuietBus.h"

#include <Arduino.h>
#include <string.h>

const char* wire(Screen s) {
  switch (s) {
    case Screen::Boot: return "BOOT";
    case Screen::ScanPrompt: return "SCAN_PROMPT";
    case Screen::Checking: return "CHECKING";
    case Screen::Granted: return "ACCESS_GRANTED";
    case Screen::Denied: return "ACCESS_DENIED";
    case Screen::ReaderError: return "READER_ERROR";
    case Screen::NoGrid: return "NO_GRID";
    case Screen::Pair: return "PAIR_CODE";
    case Screen::Status: return "STATUS";
  }
  return "STATUS";
}

Screen screenFor(const UiModel& m) {
  if (m.readerFault) return Screen::ReaderError;
  if (m.state == ChargingState::Authenticating) return Screen::Checking;
  if (m.rfid == RfidState::Denied) return Screen::Denied;
  if (m.rfid == RfidState::Authenticated && m.state == ChargingState::Ready) return Screen::Granted;
  if (!m.grid) return Screen::NoGrid;
  if (m.pairCode[0] && (m.state == ChargingState::Idle || m.state == ChargingState::Completed)) return Screen::Pair;
  // Demo: a finished session shows the "Stopped" status screen (cards still work there).
  if (m.demoMode && m.state == ChargingState::Completed) return Screen::Status;
  switch (m.state) {
    case ChargingState::Idle:
    case ChargingState::AuthRequired:
    case ChargingState::Completed:
      return Screen::ScanPrompt;
    default:
      return Screen::Status;
  }
}

#if DISPLAY_TFT

#include "../hal/TftDisplayConfig.h"

// ── GPIO conflict guard: the verified TFT wiring must never be reused. ──
namespace {
constexpr int kTftPins[] = {tftcfg::kRst, tftcfg::kCs, tftcfg::kRs, tftcfg::kWr, tftcfg::kRd,
                            tftcfg::kData[0], tftcfg::kData[1], tftcfg::kData[2], tftcfg::kData[3],
                            tftcfg::kData[4], tftcfg::kData[5], tftcfg::kData[6], tftcfg::kData[7]};
constexpr int kRfidPins[] = {cfg::kRfidSck, cfg::kRfidMiso, cfg::kRfidMosi, cfg::kRfidSs, cfg::kRfidRst};

constexpr bool pinsOverlap() {
  for (int t : kTftPins)
    for (int r : kRfidPins)
      if (t == r) return true;
  return false;
}
constexpr bool tftUsesStrapGpio12() {
  for (int t : kTftPins)
    if (t == 12) return true;
  return false;
}
static_assert(!pinsOverlap(), "GPIO conflict: an RFID pin is also a TFT pin (TFT wiring is verified; move RFID)");
constexpr bool relayPinConflicts() {
  for (int t : kTftPins)
    if (t == cfg::kRelayPin) return true;
  for (int r : kRfidPins)
    if (r == cfg::kRelayPin) return true;
  return false;
}
static_assert(!relayPinConflicts(), "GPIO conflict: the relay pin is also a TFT or RFID pin");
static_assert(!tftUsesStrapGpio12(), "GPIO12 is the flash-voltage strap and must stay off the TFT bus");

TftDisplay tft;

// Palette (RGB565).
constexpr uint16_t kBg = 0x0841;       // near-black
constexpr uint16_t kHeader = 0x05FF;   // electric cyan
constexpr uint16_t kGreen = 0x07E8;
constexpr uint16_t kRed = 0xF8A2;
constexpr uint16_t kAmber = 0xFD20;
constexpr uint16_t kGrey = 0x8410;

// Largest of the given fonts that fits the width.
void drawFit(const char* text, int y, uint16_t color, const lgfx::IFont* big, const lgfx::IFont* small) {
  const int W = tft.width();
  tft.setTextColor(color);
  tft.setTextDatum(lgfx::middle_center);
  tft.setFont(big);
  if (tft.textWidth(text) > W - 16) tft.setFont(small);
  tft.drawString(text, W / 2, y);
}

void header() {
  const int W = tft.width();
  tft.fillRect(0, 0, W, 46, kHeader);
  tft.setTextColor(TFT_BLACK);
  tft.setTextDatum(lgfx::middle_center);
  tft.setFont(&fonts::FreeSansBold12pt7b);
  tft.drawString(DEMO_MODE ? FW_PRODUCT : "SMART EV WALLBOX", W / 2, 24);  // v1.8.0 no-load build: "SMARTCHARGE v1.8.0"
}

// Status badge: filled circle with a check, cross, card or dots glyph.
enum class Badge { Card, Check, Cross, Dots, Warn };
void badge(Badge b, uint16_t color) {
  const int cx = tft.width() / 2, cy = 98, r = 30;
  tft.fillCircle(cx, cy, r, color);
  switch (b) {
    case Badge::Check:
      for (int d = -2; d <= 2; d++) {
        tft.drawLine(cx - 14, cy + d, cx - 4, cy + 10 + d, kBg);
        tft.drawLine(cx - 4, cy + 10 + d, cx + 15, cy - 11 + d, kBg);
      }
      break;
    case Badge::Cross:
      for (int d = -2; d <= 2; d++) {
        tft.drawLine(cx - 12 + d, cy - 12, cx + 12 + d, cy + 12, kBg);
        tft.drawLine(cx + 12 + d, cy - 12, cx - 12 + d, cy + 12, kBg);
      }
      break;
    case Badge::Card:
      tft.fillRoundRect(cx - 17, cy - 11, 34, 22, 4, kBg);
      tft.fillRect(cx - 17, cy - 5, 34, 4, color);
      break;
    case Badge::Dots:
      for (int i = -1; i <= 1; i++) tft.fillCircle(cx + i * 12, cy, 4, kBg);
      break;
    case Badge::Warn:
      tft.fillRect(cx - 3, cy - 16, 7, 20, kBg);
      tft.fillRect(cx - 3, cy + 9, 7, 7, kBg);
      break;
  }
}

}  // namespace

// ── Panel health ──

DisplayUi::Regs DisplayUi::readRegs() {
  Regs r;
  r.powerMode = tft.getPanel()->readCommand(0x0A, 0, 2);
  r.madctl = tft.getPanel()->readCommand(0x0B, 0, 2);
  return r;
}

static bool powerModeOk(uint32_t raw) {
  // RDDPM must report booster on, sleep out and display on (bits 7, 4, 2).
  // readCommand returns the bytes LSB first; accept the status byte in either
  // position so a differing dummy-read configuration is still safe.
  auto ok = [](uint8_t b) { return (b & 0x94) == 0x94; };
  return ok(raw & 0xFF) || ok((raw >> 8) & 0xFF);
}

// Healthy = panel awake and both registers unchanged since the verified init
// (MADCTL holds the verified orientation; a reset panel reads 0x00/0x08).
bool DisplayUi::healthy(const Regs& r) const {
  return powerModeOk(r.powerMode) && r.powerMode == baseline_.powerMode && r.madctl == baseline_.madctl;
}

bool DisplayUi::initPanel() {
  if (!tft.init()) return false;  // hardware reset (RST) + full ILI9341 init + bus config
  tft.setRotation(tftcfg::kRotation);  // verified orientation (offset_rotation in the config)
  baseline_ = readRegs();
  Serial.printf("[ui] panel regs: power=%04lX madctl=%04lX\n", (unsigned long)baseline_.powerMode,
                (unsigned long)baseline_.madctl);
  return powerModeOk(baseline_.powerMode);
}

void DisplayUi::recover(uint32_t now) {
  Serial.printf("[ui] display unresponsive -> re-initializing (attempt after %d failed checks)\n", fails_);
  const uint32_t t0 = millis();
  if (initPanel()) {
    recoveries_++;
    fails_ = 0;
    panelOk_ = true;
    retryDelayMs_ = kRetryMinMs;
    // Redraw whatever the wallbox state currently is.
    current_ = screenFor(model_);
    strlcpy(shownUser_, model_.user, sizeof(shownUser_));
    shownState_ = model_.state;
    draw(current_, model_);
    Serial.printf("[ui] display recovered in %lu ms, screen %s redrawn (recoveries=%lu)\n",
                  (unsigned long)(millis() - t0), wire(current_), (unsigned long)recoveries_);
    nextCheckMs_ = now + kHealthPeriodMs;
  } else {
    failedRecoveries_++;
    panelOk_ = false;
    Serial.printf("[ui] display recovery FAILED (power=%04lX) - retry in %lu s; check TFT wiring/5V\n",
                  (unsigned long)baseline_.powerMode, (unsigned long)(retryDelayMs_ / 1000));
    nextCheckMs_ = now + retryDelayMs_;
    retryDelayMs_ = min(retryDelayMs_ * 2, kRetryMaxMs);  // back off: no init storm on a broken wire
    fails_ = kHealthFailLimit;  // next check failing recovers again immediately
  }
}

void DisplayUi::healthTick(uint32_t now) {
  if (glitchRequested_) {
    glitchRequested_ = false;
    tft.startWrite();
    tft.writeCommand(0x01);  // SWRESET: panel returns to power-on defaults (white screen)
    tft.endWrite();
    Serial.println("[ui] TEST: panel software reset sent (display should go white, then recover)");
  }
  if (reportRequested_) {
    reportRequested_ = false;
    const Regs r = readRegs();
    Serial.printf("[ui] health: %s power=%04lX madctl=%04lX (baseline %04lX/%04lX) checks=%lu recoveries=%lu failed=%lu\n",
                  healthy(r) ? "OK" : "MISMATCH", (unsigned long)r.powerMode, (unsigned long)r.madctl,
                  (unsigned long)baseline_.powerMode, (unsigned long)baseline_.madctl, (unsigned long)checks_,
                  (unsigned long)recoveries_, (unsigned long)failedRecoveries_);
  }
  if ((int32_t)(now - nextCheckMs_) < 0) return;
  nextCheckMs_ = now + kHealthPeriodMs;
  checks_++;
  const Regs r = readRegs();
  if (healthy(r)) {
    if (fails_) Serial.printf("[ui] display check OK again after %d mismatch(es)\n", fails_);
    fails_ = 0;
    panelOk_ = true;
    return;
  }
  fails_++;
  Serial.printf("[ui] display check mismatch %d/%d: power=%04lX madctl=%04lX (expected %04lX/%04lX)\n", fails_,
                kHealthFailLimit, (unsigned long)r.powerMode, (unsigned long)r.madctl,
                (unsigned long)baseline_.powerMode, (unsigned long)baseline_.madctl);
  if (fails_ >= kHealthFailLimit) recover(now);
}

bool DisplayUi::begin() {
  const bool ok = initPanel();
  if (!ok) {
    // Keep monitoring: a panel that comes up later (5V applied late) is recovered.
    Serial.printf("[ui] display not responding after init (power=%04lX)\n", (unsigned long)baseline_.powerMode);
    fails_ = kHealthFailLimit;
    nextCheckMs_ = millis() + kRetryMinMs;
  } else {
    nextCheckMs_ = millis() + kHealthPeriodMs;
  }
  ready_ = true;
  panelOk_ = ok;
  UiModel boot{};
  boot.relayHwDisabled = RELAY_HW_DISABLED;  // interlock state visible from the first frame
  boot.demoMode = DEMO_MODE;
  draw(Screen::Boot, boot);
  return ok;
}

void DisplayUi::render(const UiModel& m) {
  if (!ready_) return;
  model_ = m;
  const uint32_t now = millis();
  const Screen s = screenFor(m);
  const bool userChanged = s == Screen::Granted && strcmp(shownUser_, m.user) != 0;
  const bool stateChanged = s == Screen::Status && (shownState_ != m.state || shownRelay_ != m.relayOn);
  // fw 1.7.4: the TFT bus is only driven between CT measurement windows (util/QuietBus.h).
  // Take the gate only when something is due, never wait: retried on the next loop() pass.
  const bool screenDue = s != current_ || userChanged || stateChanged;
  const bool stripDue = s != Screen::Boot && now - lastMeterMs_ >= 1000;
  const bool healthDue = glitchRequested_ || reportRequested_ || (int32_t)(now - nextCheckMs_) >= 0;
  if (!screenDue && !stripDue && !healthDue) return;
  QuietBus::Guard quiet(quietBus(), 0);
  if (!quiet) return;
  healthTick(now);
  if (s == current_ && !userChanged && !stateChanged) {
    // Same screen: only refresh the live measurement line (partial redraw).
    if (s != Screen::Boot && millis() - lastMeterMs_ >= 1000) {
      lastMeterMs_ = millis();
      tft.startWrite();
      drawMeterStrip(m);
      tft.endWrite();
    }
    return;
  }
  current_ = s;
  strlcpy(shownUser_, m.user, sizeof(shownUser_));
  shownState_ = m.state;
  shownRelay_ = m.relayOn;
  draw(s, m);
  Serial.printf("[ui] screen %s\n", wire(s));
}

void DisplayUi::draw(Screen s, const UiModel& m) {
  const auto* big = &fonts::FreeSansBold18pt7b;
  const auto* mid = &fonts::FreeSansBold12pt7b;
  const auto* small = &fonts::FreeSans12pt7b;
  tft.startWrite();
  tft.fillScreen(kBg);
  header();
  switch (s) {
    case Screen::Boot:
      badge(Badge::Dots, kGrey);
      drawFit("Starting...", 160, TFT_WHITE, big, mid);
      break;
    case Screen::ScanPrompt:
      badge(Badge::Card, kHeader);
      drawFit("Please scan RFID", 160, TFT_WHITE, big, mid);
      drawFit("Hold your card on the reader", 200, kGrey, small, &fonts::FreeSans9pt7b);
      break;
    case Screen::Checking:
      badge(Badge::Dots, kAmber);
      drawFit("Checking card...", 160, kAmber, big, mid);
      break;
    case Screen::Granted: {
      badge(Badge::Check, kGreen);
      drawFit("Access Granted", 160, kGreen, big, mid);
      drawFit(m.demoMode ? "Ready" : "Charging Ready", 196, TFT_WHITE, mid, small);
      if (m.user[0]) {
        char line[32];
        snprintf(line, sizeof(line), "Welcome, %s", m.user);
        drawFit(line, 224, kGrey, &fonts::FreeSans9pt7b, &fonts::FreeSans9pt7b);
      }
      break;
    }
    case Screen::Denied:
      badge(Badge::Cross, kRed);
      drawFit("Access Denied", 160, kRed, big, mid);
      drawFit("Invalid Card", 196, TFT_WHITE, mid, small);
      break;
    case Screen::ReaderError:
      badge(Badge::Warn, kRed);
      drawFit("RFID reader error", 160, kRed, big, mid);
      drawFit("Check reader wiring", 196, kGrey, small, &fonts::FreeSans9pt7b);
      break;
    case Screen::NoGrid:
      badge(Badge::Warn, kAmber);
      drawFit("No AC - no mains", 160, kAmber, big, mid);
      drawFit("Cards are ignored", 196, kGrey, small, &fonts::FreeSans9pt7b);
      break;
    case Screen::Pair: {
      badge(Badge::Card, kHeader);
      char code[12];
      snprintf(code, sizeof(code), "%.4s-%.4s", m.pairCode, m.pairCode + 4);
      drawFit("Remote pairing code", 150, kGrey, mid, small);
      drawFit(code, 186, TFT_WHITE, big, mid);
      drawFit("Enter it in the app (10 min)", 222, kGrey, &fonts::FreeSans9pt7b, &fonts::FreeSans9pt7b);
      break;
    }
    case Screen::Status: {
      const bool fault = m.state == ChargingState::Fault;
      badge(fault ? Badge::Warn : Badge::Dots, fault ? kRed : (m.relayOn && !m.relayHwDisabled ? kGreen : kHeader));
      // v1.8.0 no-load build: never claims charging - shows the contactor state instead.
      const char* title = wire(m.state);
      if (m.demoMode && !fault) title = m.relayOn ? "CONTACTOR ON" : "CONTACTOR OFF";
      drawFit(title, 160, fault ? kRed : TFT_WHITE, big, mid);
      const char* relayText = m.relayHwDisabled ? (m.relayOn ? "Relay logic ON (HW off)" : "Relay OFF (HW off)")
                                                : (m.relayOn ? "Relay ON" : "Relay OFF");
      drawFit(relayText, 192, m.relayHwDisabled ? kAmber : (m.relayOn ? kGreen : kGrey), mid, small);
      const auto* f9 = &fonts::FreeSans9pt7b;
      if (m.state == ChargingState::Charging) drawFit("Tap the same card to stop", 220, kGrey, f9, f9);
      else if (fault) drawFit(m.fault[0] ? m.fault : "Fault", 220, kRed, f9, f9);
      else if (m.state == ChargingState::Completed)
        drawFit(m.demoMode ? "Stopped - tap card to start again" : "Stopped - tap card to charge again", 220, kGrey, f9, f9);
      break;
    }
  }
  shownMeter_[0] = 0;  // screen was cleared: force the meter line
  if (s != Screen::Boot) drawMeterStrip(m);
  drawFooter(m);
  tft.endWrite();
}

void DisplayUi::drawMeterStrip(const UiModel& m) {
  if (m.demoMode) return drawDemoStrip(m);
  char line[40], line2[40], both[80];
  char v[12], i[12], h[16];
  if (m.noAc) strcpy(v, "No AC"); else if (isnan(m.voltageV)) strcpy(v, "V --"); else snprintf(v, sizeof(v), "%.0f V", m.voltageV);
  if (m.belowNoiseFloor) strcpy(i, "I <floor"); else if (isnan(m.currentA)) strcpy(i, "I --"); else snprintf(i, sizeof(i), "%.1f A", m.currentA);
  snprintf(line, sizeof(line), "%s   %s", v, i);
  if (isnan(m.houseA)) strcpy(h, "--"); else snprintf(h, sizeof(h), "%.1f A", m.houseA);
  if (!strcmp(m.lmState, "DISABLED")) strcpy(line2, "EV sensor only - no house CT");
  else snprintf(line2, sizeof(line2), "House %s  LM %s", h, m.lmState[0] ? m.lmState : "--");
  if (m.advisory[0]) strlcpy(line2, m.advisory, sizeof(line2));  // edge-AI warning replaces the house line
  if (m.notice[0]) strlcpy(line2, m.notice, sizeof(line2));      // UV / link status has priority (Run 6)
  snprintf(both, sizeof(both), "%s|%s", line, line2);
  if (strcmp(both, shownMeter_) == 0) return;
  strlcpy(shownMeter_, both, sizeof(shownMeter_));
  tft.fillRect(0, 240, tft.width(), 52, kBg);
  drawFit(line, 254, TFT_WHITE, &fonts::FreeSansBold12pt7b, &fonts::FreeSans9pt7b);
  const bool lmOk = (!strcmp(m.lmState, "OK") || !strcmp(m.lmState, "DISABLED")) && !m.advisory[0] && !m.notice[0];
  drawFit(line2, 280, lmOk ? kGrey : kAmber, &fonts::FreeSans9pt7b, &fonts::FreeSans9pt7b);
}

// DEMO_MODE strip: live V / Hz / I (asterisk = uncalibrated), then energy +
// cost + auto-stop countdown while charging, else the load-management status,
// and a permanent footnote. All values LIVE.
void DisplayUi::drawDemoStrip(const UiModel& m) {
  char l1[40], l2[48], all[120];
  char v[10], f[10], i[12];
  if (m.noAc) strcpy(v, "No AC"); else if (isnan(m.voltageV)) strcpy(v, "-- V"); else snprintf(v, sizeof(v), "%.0fV", m.voltageV);
  if (isnan(m.frequencyHz)) strcpy(f, "-- Hz"); else snprintf(f, sizeof(f), "%.1fHz", m.frequencyHz);
  if (m.belowNoiseFloor) strcpy(i, "I<floor"); else if (isnan(m.currentA)) strcpy(i, "-- A"); else snprintf(i, sizeof(i), "%.1fA%s", m.currentA, m.currentCalibrated ? "" : "*");
  snprintf(l1, sizeof(l1), "%s  %s  %s", v, f, i);
  // v1.8.0: no energy / cost on the no-load build (nothing is charged); "Below Noise Floor" spelled out.
  if (m.demoLeftS >= 0)
    snprintf(l2, sizeof(l2), "Contactor ON - auto-stop in %ds", m.demoLeftS);
  else if (m.belowNoiseFloor)
    strcpy(l2, "Current: Below Noise Floor");
  else if (!strcmp(m.lmState, "UNAVAILABLE") || !strcmp(m.lmState, "DISABLED"))
    strcpy(l2, "LM: house CT not installed");
  else
    snprintf(l2, sizeof(l2), "LM %s  house %.1f A", m.lmState, m.houseA);
  snprintf(all, sizeof(all), "%s|%s", l1, l2);
  if (strcmp(all, shownMeter_) == 0) return;
  strlcpy(shownMeter_, all, sizeof(shownMeter_));
  tft.fillRect(0, 238, tft.width(), 56, kBg);
  drawFit(l1, 250, TFT_WHITE, &fonts::FreeSansBold12pt7b, &fonts::FreeSans9pt7b);
  drawFit(l2, 274, m.demoLeftS >= 0 ? TFT_WHITE : kGrey, &fonts::FreeSans9pt7b, &fonts::Font0);
}

void DisplayUi::drawFooter(const UiModel& m) {
  if (!m.relayHwDisabled) return;  // relay-live builds: normal product UI (no footer, owner 2026-11-28)
  const int W = tft.width(), H = tft.height();
  tft.fillRect(0, H - 26, W, 26, kAmber);
  tft.setTextColor(TFT_BLACK);
  tft.setTextDatum(lgfx::middle_center);
  const char* text = "RELAY HW DISABLED";
  tft.setFont(&fonts::FreeSansBold9pt7b);
  if (tft.textWidth(text) > W - 6) tft.setFont(&fonts::FreeSans9pt7b);
  if (tft.textWidth(text) > W - 6) tft.setFont(&fonts::Font2);
  tft.drawString(text, W / 2, H - 13);
}

#else  // !DISPLAY_TFT

bool DisplayUi::begin() { return false; }
void DisplayUi::render(const UiModel&) {}
void DisplayUi::draw(Screen, const UiModel&) {}

#endif
