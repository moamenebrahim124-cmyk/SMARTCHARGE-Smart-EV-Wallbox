#pragma once
// Real MFRC522 RFID reader (13.56 MHz, ISO 14443A) on the ESP32 VSPI bus.
//
// Responsibilities (hardware only): detect a card, read its UID, report it
// once per presentation, and report reader health. It makes NO authorization
// decision — the WallboxController / CardDirectory do that.
//
// Wiring (3.3 V only — see docs/RFID_MFRC522.md):
//   SDA/SS→GPIO5  SCK→GPIO18  MOSI→GPIO23  MISO→GPIO19  RST→GPIO22  IRQ→n.c.
//
// Polling runs on its own FreeRTOS task: a scan with no card waits for the
// MFRC522 timeout (~25 ms), which must not block loop() or the web server.

#include <MFRC522.h>
#include <atomic>
#include <freertos/queue.h>

#include "../config.h"
#include "Interfaces.h"

class Mfrc522RfidReader : public RfidReader {
 public:
  Mfrc522RfidReader() : mfrc_(cfg::kRfidSs, cfg::kRfidRst) {}

  bool simulated() const override { return false; }
  void begin() override;
  bool poll(RfidScan& out) override;          // non-blocking: dequeues scans from the task
  bool healthy() const override { return healthy_; }
  const char* describe() const override { return describe_; }

  uint8_t versionRegister() const { return version_; }
  uint32_t scans() const { return scans_.load(); }
  uint32_t readErrors() const { return readErrors_.load(); }
  uint32_t selfResets() const { return resets_.load(); }  // spontaneous module resets recovered

  // Runs a low-level SPI/wiring diagnostic on the reader task and prints it.
  void requestDiagnostics() { diagRequested_ = true; }

  // Last two UID bytes only, e.g. "..4F:2A" — never log a full UID.
  static void maskForLog(const char* uid, char* out, size_t n);

 private:
  static void taskEntry(void* self);
  void run();
  bool initChip();                           // hard reset + PCD_Init + version check
  // Fail-safe identification: 0x00/0xFF version = nothing answering; then a
  // read-back of registers written by PCD_Init must match (floating/miswired
  // MISO cannot pass). Clone version IDs (e.g. 0x18) are accepted.
  bool commsOk();
  bool readUid(char* out, size_t n);         // WUPA + select + HALT
  void updateDescription();
  void runDiagnostics();
  uint8_t rawRead(uint8_t reg, uint32_t hz);
  void rawWrite(uint8_t reg, uint8_t value, uint32_t hz);

  MFRC522 mfrc_;
  QueueHandle_t queue_ = nullptr;
  volatile bool healthy_ = false;
  volatile uint8_t version_ = 0;
  std::atomic<uint32_t> scans_{0};
  std::atomic<uint32_t> readErrors_{0};
  std::atomic<uint32_t> resets_{0};
  char describe_[40] = "MFRC522 (not initialised)";
  volatile bool diagRequested_ = false;

  // Repeated-read suppression (task-local).
  char latched_[24] = {0};
  bool latchActive_ = false;
  uint32_t lastPresentMs_ = 0;
};
