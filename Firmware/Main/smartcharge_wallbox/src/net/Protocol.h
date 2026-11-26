#pragma once
// SmartCharge protocol v1 — JSON frames shared by WebSocket, HTTP and serial.
// Field names/units must match smartcharge/lib/services/esp32/esp32_codec.dart
// and docs/ESP32_PROTOCOL.md.

#include <ArduinoJson.h>

#include "../core/WallboxController.h"

struct SimulationHooks;  // defined in main (null in real-hardware builds)

namespace protocol {

// Wall-clock helpers: Unix seconds if NTP-synced, else 0 (app then uses
// its own receive time; relative "agoS"/"durationS" fields stay exact).
uint32_t epochNow();
uint32_t epochAt(uint32_t atMs);

void telemetry(JsonDocument& doc, const WallboxController& wb, uint32_t seq, const char* ctModel);
void hello(JsonDocument& doc, const WallboxController& wb);
void session(JsonObject o, const SessionRecord& s, bool withProfile);
void event(JsonObject o, const EventRecord& e);
void eventFrame(JsonDocument& doc, const EventRecord& e);
void rfidFrame(JsonDocument& doc, const char* result, const char* user, const char* uid);
// Run 6: data buffered during a communication loss (samples, ended sessions,
// events), delivered once on reconnect (cloud sync body / app hello).
void offlineSync(JsonObject o, const WallboxController& wb);

// Executes one {"type":"cmd"} frame and fills the {"type":"ack"} reply.
// remote=true (app WebSocket/HTTP, cloud): mutating commands are rejected with
// OFFLINE while the link is OFFLINE/RECONNECTED (Run 6 comm-loss policy);
// STOP_CHARGING is always accepted (Run 7).
// remote=false: serial console (local).
void handleCommand(WallboxController& wb, JsonDocument& in, JsonDocument& ack, bool remote = true);

}  // namespace protocol
