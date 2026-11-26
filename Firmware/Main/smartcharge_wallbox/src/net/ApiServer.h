#pragma once
// Local-network API on port 80 (never exposed to the Internet):
//
//   WebSocket  /ws                    protocol v1 (telemetry push 2 Hz, events, rfid, cmd/ack)
//   HTTP       GET  /api/v1/hello     protocol v1 (app fallback transport)
//              GET  /api/v1/telemetry
//              POST /api/v1/cmd       {"type":"cmd",...} → ack
//   REST test  GET  /api/health, /api/status, /api/measurements, /api/session,
//                   /api/sessions, /api/events
//              POST /api/charging/start|stop|pause|resume, /api/auth/request,
//                   /api/fault/clear
//              POST /api/rfid/simulate  {"authorized":true}
//              POST /api/grid/simulate  {"available":false}
//              POST /api/fault/simulate {"fault":"VOLTAGE_SENSOR","active":true}
//              POST /api/sim/load       {"amps":16}
//              POST /api/sim/offline    {"seconds":20}   (API unreachable, Wi-Fi up)
//
// Comm-loss policy (Run 6): control routes and mutating protocol commands are
// rejected with OFFLINE while the link is OFFLINE/RECONNECTED (STOP always
// accepted, Run 7); the first
// hello after a reconnect carries the buffered data ("offline" block).

#include <ESPAsyncWebServer.h>

#include <deque>

#include "../core/WallboxController.h"
#include "SimulationHooks.h"

class ApiServer {
 public:
  ApiServer(WallboxController& wb, CurrentSensor& cs, SimulationHooks* sim)
      : wb_(wb), cs_(cs), sim_(sim), server_(cfg::kHttpPort), ws_("/ws") {}

  void begin();
  void loop();  // push telemetry + queued frames
  uint32_t clients() { return ws_.count(); }
  uint32_t seq() const { return seq_; }

  // Queue a frame for all WebSocket clients (thread-safe, called under StateLock).
  void broadcast(String frame) { outbox_.push_back(std::move(frame)); }

  String telemetryJson();

  // Bench test: make the wallbox API unreachable for `ms` (Wi-Fi stays up)
  // to exercise the app's communication-loss handling.
  void suspend(uint32_t ms);
  bool suspended() const { return suspended_; }
  /// Local app link (Run 6 comm-loss policy): a WebSocket client, or protocol
  /// v1 HTTP polling within the last kAppHttpWindowMs.
  bool appConnected() const;
  static constexpr uint32_t kAppHttpWindowMs = 5000;

 private:
  void routes();
  void onWsEvent(AsyncWebSocket* server, AsyncWebSocketClient* client, AwsEventType type, void* arg, uint8_t* data, size_t len);
  void sendJson(AsyncWebServerRequest* req, int code, JsonDocument& doc);
  void sendResult(AsyncWebServerRequest* req, Reject r);

  WallboxController& wb_;
  CurrentSensor& cs_;
  SimulationHooks* sim_;
  AsyncWebServer server_;
  AsyncWebSocket ws_;
  std::deque<String> outbox_;
  uint32_t seq_ = 0;
  uint32_t lastPushMs_ = 0;
  uint32_t lastCleanupMs_ = 0;
  volatile bool suspended_ = false;
  uint32_t suspendedUntilMs_ = 0;
  volatile uint32_t lastAppHttpMs_ = 0;
  volatile bool appHttpSeen_ = false;
  void noteAppHttp() { lastAppHttpMs_ = millis(); appHttpSeen_ = true; }
  bool offline(AsyncWebServerRequest* req);
};
