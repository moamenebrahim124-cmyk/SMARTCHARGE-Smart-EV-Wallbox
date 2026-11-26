#pragma once
// Cloud relay link (remote monitoring/control over the internet).
//
// The ESP32 makes OUTBOUND HTTPS requests only (no port forwarding):
//   POST {url}/api/device/sync   telemetry + command acks  →  pending commands
//   POST {url}/api/device/pair-code   one-time app pairing code
//   POST {url}/api/device/register    one-time provisioning (registration key)
// TLS: server certificate verified against the bundled Let's Encrypt roots.
//
// Safety: every cloud command is executed through protocol::handleCommand —
// the SAME validation as local commands (state machine, duplicate command IDs,
// START bound to the local RFID authorization, faults). The cloud can never
// energize the relay by itself. Commands past their expiry are rejected.
// Connectivity loss changes nothing locally (no auto start/stop): the session
// continues with all local protection. Run 6: commands are rejected with
// OFFLINE while the link is OFFLINE/RECONNECTED (STOP always accepted, Run 7); the first sync after an outage
// uploads the buffered samples/sessions/events ("offline" block).
//
// All network I/O runs in its own FreeRTOS task: the main loop (and its
// watchdog) never blocks on the internet.

#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>

class WallboxController;

class CloudLink {
 public:
  explicit CloudLink(WallboxController& wb) : wb_(wb) {}

  void begin();  // loads NVS config, starts the task

  // Serial console requests (executed by the cloud task, never in loop()).
  void requestProvision(const String& url, const String& registrationKey);
  void requestPairCode();
  void clearConfig();
  void printStatus();

  bool configured() const { return configured_; }
  bool online() const { return online_; }

  /// Active pairing code for the TFT ("" when none).
  String pairCode() const;

 private:
  static void taskMain(void* self);
  void run();
  bool sync();
  bool provision();
  bool sendPairCode();
  int post(const char* path, const String& body, String& response, const char* extraHeader = nullptr,
           const char* extraValue = nullptr);
  void addAck(const String& ackJson);

  WallboxController& wb_;
  String url_, secret_, deviceId_;
  volatile bool configured_ = false;
  volatile bool online_ = false;
  uint32_t pollMs_ = 10000;
  uint32_t lastOkMs_ = 0;
  uint32_t failures_ = 0;
  uint32_t syncs_ = 0;

  // Requests from the console.
  SemaphoreHandle_t mu_ = nullptr;
  bool wantProvision_ = false, wantPair_ = false;
  String provUrl_, provKey_;
  String acks_[8];
  int ackCount_ = 0;
  char pairCode_[9] = {0};
  uint32_t pairUntilMs_ = 0;
  uint32_t seq_ = 0;
};
