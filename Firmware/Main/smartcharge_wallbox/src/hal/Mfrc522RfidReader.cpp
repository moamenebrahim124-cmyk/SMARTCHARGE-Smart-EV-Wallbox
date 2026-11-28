#include "../config.h"

#if RFID_BACKEND == RFID_MFRC522

#include <SPI.h>

#include "Mfrc522RfidReader.h"
#include "../util/QuietBus.h"

static const char* chipName(uint8_t v) {
  switch (v) {
    case 0x91: return "MFRC522 v1.0";
    case 0x92: return "MFRC522 v2.0";
    case 0x88: return "FM17522 (clone)";
    case 0x12: return "MFRC522 (counterfeit)";
    case 0xB2: return "FM17522E (clone)";
    case 0x18: return "RC522-compatible clone";
    default: return "unknown chip";
  }
}

void Mfrc522RfidReader::maskForLog(const char* uid, char* out, size_t n) {
  const size_t len = strlen(uid);
  snprintf(out, n, "..%s", len > 5 ? uid + len - 5 : uid);
}

bool Mfrc522RfidReader::commsOk() {
  version_ = mfrc_.PCD_ReadRegister(MFRC522::VersionReg);
  // 0x00/0xFF = nothing answering. Other values include RC522-compatible
  // clones (e.g. 0x18) that are not in the datasheet list, so the version is
  // informational; the register read-back below is the actual proof.
  if (version_ == 0x00 || version_ == 0xFF) return false;
  // PCD_Init wrote these timer registers (25 ms timeout). Reading them back
  // proves real two-way SPI with an MFRC522-compatible register file — a
  // floating or miswired MISO line cannot pass this.
  // v1.8.0: the antenna-driver check (TxControlReg bits 0..1) is done in initChip()
  // right after PCD_Init, BEFORE the field is switched off. Since 1.7.4 the field is
  // off between polls, so checking it here made every init and health check fail.
  return mfrc_.PCD_ReadRegister(MFRC522::TPrescalerReg) == 0xA9 &&
         mfrc_.PCD_ReadRegister(MFRC522::TReloadRegL) == 0xE8;
}

void Mfrc522RfidReader::updateDescription() {
  if (healthy_) snprintf(describe_, sizeof(describe_), "%s (0x%02X)", chipName(version_), version_);
  else snprintf(describe_, sizeof(describe_), "MFRC522 not responding (0x%02X)", version_);
}

bool Mfrc522RfidReader::initChip() {
  mfrc_.PCD_Init(cfg::kRfidSs, cfg::kRfidRst);  // hard reset via RST, timer setup, antenna on
  // The antenna drivers must switch on, or no card can ever be detected even though SPI works.
  const bool antennaOk = (mfrc_.PCD_ReadRegister(MFRC522::TxControlReg) & 0x03) == 0x03;
  mfrc_.PCD_AntennaOff();  // fw 1.7.4: 13.56 MHz field only during a poll (CT noise, QuietBus.h)
  delay(5);
  healthy_ = antennaOk && commsOk();
  updateDescription();
  return healthy_;
}

void Mfrc522RfidReader::begin() {
  SPI.begin(cfg::kRfidSck, cfg::kRfidMiso, cfg::kRfidMosi, cfg::kRfidSs);
  queue_ = xQueueCreate(4, sizeof(RfidScan));
  if (initChip()) {
    Serial.printf("[rfid] %s detected on SPI (SS=%d SCK=%d MOSI=%d MISO=%d RST=%d), VersionReg=0x%02X, self-check OK\n",
                  chipName(version_), cfg::kRfidSs, cfg::kRfidSck, cfg::kRfidMosi, cfg::kRfidMiso, cfg::kRfidRst,
                  version_);
  } else {
    Serial.printf("[rfid] ERROR: MFRC522 not detected (VersionReg=0x%02X, %s). Check 3.3V/GND and SPI wiring, or run `rfid diag`. "
                  "Card authorization disabled - charging cannot be authorized.\n",
                  version_, (version_ == 0x00 || version_ == 0xFF) ? "no device answering" : "register read-back failed");
  }
  // Core 1, low priority: SPI waits must not delay Wi-Fi (core 0) or measurements.
  xTaskCreatePinnedToCore(taskEntry, "rfid", 4096, this, 1, nullptr, 1);
}

bool Mfrc522RfidReader::poll(RfidScan& out) {
  return queue_ && xQueueReceive(queue_, &out, 0) == pdTRUE;
}

void Mfrc522RfidReader::taskEntry(void* self) { static_cast<Mfrc522RfidReader*>(self)->run(); }

bool Mfrc522RfidReader::readUid(char* out, size_t n) {
  // WUPA (not REQA) also wakes cards we HALTed earlier, so a card that stays
  // on the reader keeps being seen — that is how removal is detected.
  // fw 1.7.4: field on only for this poll (ISO 14443: >= 5 ms of field before the first command).
  struct Field {
    MFRC522& m;
    explicit Field(MFRC522& r) : m(r) { m.PCD_AntennaOn(); delay(cfg::kRfidFieldSettleMs); }
    ~Field() { m.PCD_AntennaOff(); }
  } field(mfrc_);
  byte atqa[2];
  byte size = sizeof(atqa);
  const MFRC522::StatusCode st = mfrc_.PICC_WakeupA(atqa, &size);
  if (st != MFRC522::STATUS_OK && st != MFRC522::STATUS_COLLISION) return false;  // no card in field
  if (!mfrc_.PICC_ReadCardSerial()) {  // anticollision/select failed (card moving, partial read)
    readErrors_++;
    return false;
  }
  size_t pos = 0;
  out[0] = 0;
  for (byte i = 0; i < mfrc_.uid.size && pos + 3 < n; i++) {
    pos += snprintf(out + pos, n - pos, i ? ":%02X" : "%02X", mfrc_.uid.uidByte[i]);
  }
  mfrc_.PICC_HaltA();
  return true;
}

// ───────────────────────── Wiring diagnostic (`rfid diag`) ─────────────────────────

uint8_t Mfrc522RfidReader::rawRead(uint8_t reg, uint32_t hz) {
  SPI.beginTransaction(SPISettings(hz, MSBFIRST, SPI_MODE0));
  digitalWrite(cfg::kRfidSs, LOW);
  SPI.transfer(0x80 | (reg << 1));  // MFRC522 address byte: MSB=1 read, bits 6..1 = register
  const uint8_t v = SPI.transfer(0);
  digitalWrite(cfg::kRfidSs, HIGH);
  SPI.endTransaction();
  return v;
}

void Mfrc522RfidReader::rawWrite(uint8_t reg, uint8_t value, uint32_t hz) {
  SPI.beginTransaction(SPISettings(hz, MSBFIRST, SPI_MODE0));
  digitalWrite(cfg::kRfidSs, LOW);
  SPI.transfer(reg << 1);
  SPI.transfer(value);
  digitalWrite(cfg::kRfidSs, HIGH);
  SPI.endTransaction();
}

void Mfrc522RfidReader::runDiagnostics() {
  constexpr uint8_t kVersionReg = 0x37, kTReloadRegL = 0x2D;
  Serial.println("[rfid-diag] ---- MFRC522 wiring diagnostic ----");
  Serial.printf("[rfid-diag] pins SS=%d SCK=%d MOSI=%d MISO=%d RST=%d (IRQ unused)\n", cfg::kRfidSs, cfg::kRfidSck,
                cfg::kRfidMosi, cfg::kRfidMiso, cfg::kRfidRst);

  // 1) Is MISO driven by the chip when selected? A connected, powered MFRC522
  //    drives MISO while SS is low; an unconnected/unpowered one leaves it floating.
  SPI.end();
  pinMode(cfg::kRfidSs, OUTPUT);
  digitalWrite(cfg::kRfidSs, LOW);
  pinMode(cfg::kRfidMiso, INPUT_PULLUP);
  delayMicroseconds(200);
  const int withPullUp = digitalRead(cfg::kRfidMiso);
  pinMode(cfg::kRfidMiso, INPUT_PULLDOWN);
  delayMicroseconds(200);
  const int withPullDown = digitalRead(cfg::kRfidMiso);
  digitalWrite(cfg::kRfidSs, HIGH);
  const bool floating = withPullUp == 1 && withPullDown == 0;
  Serial.printf("[rfid-diag] MISO with SS low: pull-up->%d pull-down->%d => %s\n", withPullUp, withPullDown,
                floating ? "FLOATING (not driven: no power, GND missing, MISO/SS wire open)" : "driven by a device");
  SPI.begin(cfg::kRfidSck, cfg::kRfidMiso, cfg::kRfidMosi, cfg::kRfidSs);

  // 2) Hard reset through RST.
  pinMode(cfg::kRfidRst, OUTPUT);
  digitalWrite(cfg::kRfidRst, LOW);
  delay(20);
  digitalWrite(cfg::kRfidRst, HIGH);
  delay(60);

  // 3) VersionReg at decreasing SPI clocks (long jumper wires fail at 4 MHz first).
  const uint32_t clocks[] = {4000000, 1000000, 400000, 100000};
  for (uint32_t hz : clocks) {
    uint8_t v[3];
    for (auto& x : v) x = rawRead(kVersionReg, hz);
    Serial.printf("[rfid-diag] VersionReg @%7lu Hz: 0x%02X 0x%02X 0x%02X  %s\n", (unsigned long)hz, v[0], v[1], v[2],
                  v[0] == v[1] && v[1] == v[2] && v[0] != 0x00 && v[0] != 0xFF ? "<- stable" : "");
  }

  // 4) Register write/read-back at 1 MHz (proves MOSI + MISO + SCK + SS together).
  bool rw = true;
  for (uint8_t pattern : {0x5A, 0xA5, 0x3C}) {
    rawWrite(kTReloadRegL, pattern, 1000000);
    const uint8_t back = rawRead(kTReloadRegL, 1000000);
    Serial.printf("[rfid-diag] write 0x%02X -> read back 0x%02X %s\n", pattern, back, back == pattern ? "OK" : "MISMATCH");
    rw &= back == pattern;
  }
  Serial.printf("[rfid-diag] RESULT: %s\n",
                rw ? "SPI link OK - reader responds (re-initialising)"
                   : (floating ? "no device answering: check 3.3V, GND, SDA->GPIO5, MISO->GPIO19"
                               : "device answers but data is wrong: check SCK->18 / MOSI->23 / MISO->19 not swapped, "
                                 "shorten wires, confirm the module is an MFRC522 (not PN532/RDM6300)"));
  Serial.println("[rfid-diag] ----------------------------------");
}

void Mfrc522RfidReader::run() {
  uint32_t lastHealthMs = millis();
  uint32_t lastReinitMs = millis();
  int commsFailures = 0;
  for (;;) {
    // fw 1.7.4: all reader SPI traffic happens between measurement windows (QuietBus.h).
    QuietBus::Guard quiet(quietBus(), cfg::kRfidQuietWaitMs);
    if (!quiet) continue;  // metering holds the bus; the wait above already paced this loop
    const uint32_t now = millis();

    if (diagRequested_) {
      diagRequested_ = false;
      runDiagnostics();
      if (initChip()) {
        commsFailures = 0;
        Serial.printf("[rfid] reader ready: %s\n", describe_);
      } else {
        Serial.printf("[rfid] reader still not usable: %s\n", describe_);
      }
      continue;
    }

    // ── Health supervision (never scans while unhealthy) ──
    if (!healthy_) {
      if (now - lastReinitMs >= cfg::kRfidReinitMs) {
        lastReinitMs = now;
        if (initChip()) {
          commsFailures = 0;
          Serial.printf("[rfid] reader recovered: %s\n", describe_);
        }
      }
      quiet.release();
    vTaskDelay(pdMS_TO_TICKS(cfg::kRfidPollMs));
      continue;
    }
    if (now - lastHealthMs >= cfg::kRfidHealthCheckMs) {
      lastHealthMs = now;
      if (commsOk()) {
        commsFailures = 0;
      } else if (version_ != 0x00 && version_ != 0xFF) {
        // The chip answers but lost its configuration: the module reset itself
        // (typically a dip on its 3.3 V supply or a loose jumper). While in
        // this state it cannot read cards (fail-safe). Re-initialise at once
        // instead of raising a reader fault; count it for diagnostics.
        const uint8_t pre = mfrc_.PCD_ReadRegister(MFRC522::TPrescalerReg);
        const uint8_t rel = mfrc_.PCD_ReadRegister(MFRC522::TReloadRegL);
        resets_++;
        if (initChip()) {
          commsFailures = 0;
          Serial.printf("[rfid] WARNING: reader lost its configuration (TPrescaler=0x%02X TReloadL=0x%02X; module "
                        "reset? check 3.3V supply/wiring) - re-initialised (#%lu)\n",
                        pre, rel, (unsigned long)resets_.load());
        } else {
          commsFailures = 2;  // re-init failed: fall through to the fault path below
        }
      } else {
        ++commsFailures;
      }
      if (commsFailures >= 2) {
        healthy_ = false;
        latchActive_ = false;
        lastReinitMs = now;
        updateDescription();
        Serial.printf("[rfid] ERROR: reader stopped responding (VersionReg=0x%02X). Authorization disabled.\n",
                      version_);
        continue;
      }
    }

    // ── Card detection, one event per presentation ──
    char uid[24];
    if (readUid(uid, sizeof(uid))) {
      lastPresentMs_ = now;
      if (!latchActive_ || strcmp(uid, latched_) != 0) {
        strlcpy(latched_, uid, sizeof(latched_));
        latchActive_ = true;
        RfidScan scan;
        strlcpy(scan.uid, uid, sizeof(scan.uid));
        char masked[12];
        maskForLog(uid, masked, sizeof(masked));
        if (xQueueSend(queue_, &scan, 0) == pdTRUE) {
          scans_++;
          Serial.printf("[rfid] card detected uid=%s (%d bytes)\n", masked, (int)((strlen(uid) + 1) / 3));
        } else {
          Serial.println("[rfid] scan queue full, card dropped");
        }
      }
    } else if (latchActive_ && now - lastPresentMs_ > cfg::kRfidCardGoneMs) {
      latchActive_ = false;
      Serial.println("[rfid] card removed");
    }
    quiet.release();
    vTaskDelay(pdMS_TO_TICKS(cfg::kRfidPollMs));
  }
}

#endif  // RFID_BACKEND == RFID_MFRC522
