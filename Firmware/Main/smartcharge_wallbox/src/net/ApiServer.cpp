#include "ApiServer.h"

#include <WiFi.h>

#include "../util/Lock.h"
#include "Protocol.h"

// Collects a POST body into request->_tempObject (freed by the request).
static void collectBody(AsyncWebServerRequest* req, uint8_t* data, size_t len, size_t index, size_t total) {
  if (total > 4096) return;
  if (index == 0) {
    req->_tempObject = malloc(total + 1);
    if (!req->_tempObject) return;
  }
  if (!req->_tempObject) return;
  memcpy(static_cast<char*>(req->_tempObject) + index, data, len);
  if (index + len == total) static_cast<char*>(req->_tempObject)[total] = 0;
}

static bool parseBody(AsyncWebServerRequest* req, JsonDocument& doc) {
  if (!req->_tempObject) return false;
  return deserializeJson(doc, static_cast<const char*>(req->_tempObject)) == DeserializationError::Ok;
}

String ApiServer::telemetryJson() {
  StateLock lock;
  JsonDocument doc;
  protocol::telemetry(doc, wb_, ++seq_, cs_.ctModel());
  String out;
  serializeJson(doc, out);
  return out;
}

void ApiServer::sendJson(AsyncWebServerRequest* req, int code, JsonDocument& doc) {
  String out;
  serializeJson(doc, out);
  AsyncWebServerResponse* res = req->beginResponse(code, "application/json", out);
  res->addHeader("Cache-Control", "no-store");
  req->send(res);
}

void ApiServer::sendResult(AsyncWebServerRequest* req, Reject r) {
  JsonDocument doc;
  doc["ok"] = r == Reject::None;
  if (r != Reject::None) doc["reason"] = wire(r);
  {
    StateLock lock;
    doc["state"] = wire(wb_.state());
    doc["contactor"] = wb_.contactorClosed() ? "CLOSED" : "OPEN";
    doc["grid"] = wb_.gridAvailable();
    doc["backup"] = wb_.backupActive();
    doc["rfid"] = wire(wb_.rfidState());
  }
  sendJson(req, r == Reject::None ? 200 : (r == Reject::Unsupported ? 501 : 409), doc);
}

bool ApiServer::offline(AsyncWebServerRequest* req) {
  if (!suspended_) return false;
  req->send(503, "application/json", "{\"ok\":false,\"reason\":\"OFFLINE\"}");
  return true;
}

void ApiServer::suspend(uint32_t ms) {
  suspendedUntilMs_ = millis() + ms;
  suspended_ = true;
  ws_.enable(false);  // new /ws upgrades are refused
  ws_.closeAll(1001, "wallbox offline");
  Serial.printf("[api] SUSPENDED for %lu ms (simulated communication loss)\n", (unsigned long)ms);
}

bool ApiServer::appConnected() const {
  if (suspended_) return false;
  if (const_cast<AsyncWebSocket&>(ws_).count() > 0) return true;
  return appHttpSeen_ && millis() - lastAppHttpMs_ < kAppHttpWindowMs;
}

void ApiServer::begin() {
  ws_.onEvent([this](AsyncWebSocket* s, AsyncWebSocketClient* c, AwsEventType t, void* a, uint8_t* d, size_t l) {
    onWsEvent(s, c, t, a, d, l);
  });
  server_.addHandler(&ws_);
  routes();
  server_.begin();
}

void ApiServer::onWsEvent(AsyncWebSocket*, AsyncWebSocketClient* client, AwsEventType type, void* arg, uint8_t* data,
                          size_t len) {
  if (type == WS_EVT_CONNECT) {
    Serial.printf("[ws] client #%lu connected from %s\n", (unsigned long)client->id(), client->remoteIP().toString().c_str());
    JsonDocument h;
    {
      StateLock lock;
      protocol::hello(h, wb_);
      // Run 6: first app contact after an outage receives the buffered data.
      if (wb_.offlineSyncPending()) {
        protocol::offlineSync(h["offline"].to<JsonObject>(), wb_);
        wb_.markLinkSynced();
      }
    }
    String out;
    serializeJson(h, out);
    client->text(out);
    client->text(telemetryJson());
  } else if (type == WS_EVT_DISCONNECT) {
    Serial.printf("[ws] client #%lu disconnected\n", (unsigned long)client->id());
  } else if (type == WS_EVT_DATA) {
    auto* info = static_cast<AwsFrameInfo*>(arg);
    if (!(info->final && info->index == 0 && info->len == len && info->opcode == WS_TEXT)) return;
    JsonDocument in, ack;
    if (deserializeJson(in, data, len) != DeserializationError::Ok) return;
    {
      StateLock lock;
      protocol::handleCommand(wb_, in, ack);
    }
    Serial.printf("[ws] cmd %s -> %s\n", in["cmd"] | "?", ack["ok"] ? "ok" : (ack["reason"] | "rejected"));
    String out;
    serializeJson(ack, out);
    client->text(out);
    lastPushMs_ = 0;  // push fresh telemetry right after a command
  }
}

void ApiServer::loop() {
  const uint32_t now = millis();
  if (suspended_) {
    if ((int32_t)(now - suspendedUntilMs_) < 0) {
      StateLock lock;
      outbox_.clear();
      return;
    }
    suspended_ = false;
    ws_.enable(true);
    Serial.println("[api] RESUMED");
  }
  std::deque<String> frames;
  {
    StateLock lock;
    frames.swap(outbox_);
    // Run 6: RECONNECTED with an app on the WebSocket -> deliver the buffered
    // data once ({"type":"sync","offline":{...}}), then remote commands are enabled.
    if (wb_.offlineSyncPending() && ws_.count() > 0) {
      JsonDocument d;
      d["v"] = PROTOCOL_VERSION;
      d["type"] = "sync";
      protocol::offlineSync(d["offline"].to<JsonObject>(), wb_);
      String f;
      serializeJson(d, f);
      frames.push_front(std::move(f));
      wb_.markLinkSynced();
    }
  }
  for (auto& f : frames) ws_.textAll(f);

  if (now - lastPushMs_ >= cfg::kTelemetryPeriodMs) {
    lastPushMs_ = now;
    if (ws_.count() > 0) ws_.textAll(telemetryJson());
  }
  if (now - lastCleanupMs_ > 1000) {
    lastCleanupMs_ = now;
    ws_.cleanupClients();
  }
}

void ApiServer::routes() {
  // ── Protocol v1 over HTTP (app fallback transport) ──
  server_.on("/api/v1/hello", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    noteAppHttp();
    JsonDocument d;
    {
      StateLock lock;
      protocol::hello(d, wb_);
      if (wb_.offlineSyncPending()) {  // Run 6: HTTP fallback transport gets the buffer too
        protocol::offlineSync(d["offline"].to<JsonObject>(), wb_);
        wb_.markLinkSynced();
      }
    }
    sendJson(req, 200, d);
  });
  server_.on("/api/v1/telemetry", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    noteAppHttp();
    req->send(200, "application/json", telemetryJson());
  });
  server_.on(
      "/api/v1/cmd", HTTP_POST,
      [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
        JsonDocument in, ack;
        if (!parseBody(req, in)) {
          ack["v"] = PROTOCOL_VERSION;
          ack["type"] = "ack";
          ack["ok"] = false;
          ack["reason"] = "UNKNOWN";
          return sendJson(req, 400, ack);
        }
        {
          StateLock lock;
          protocol::handleCommand(wb_, in, ack);
        }
        sendJson(req, 200, ack);
      },
      nullptr, collectBody);

  // ── REST test/diagnostic API ──
  // Raw ADC window (read-only): ?ch=i (GPIO34 CT, default) or ?ch=v (GPIO35).
  server_.on("/api/v1/diag/raw", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    extern bool rawSnapshotJson(const String& ch, String& out);
    const String ch = req->hasParam("ch") ? req->getParam("ch")->value() : String("i");
    String js;
    if (!rawSnapshotJson(ch, js)) return req->send(503, "application/json", "{\"error\":\"no snapshot\"}");
    req->send(200, "application/json", js);
  });
  server_.on("/api/health", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    JsonDocument d;
    d["ok"] = true;
    d["fw"] = FW_VERSION;
    d["build"] = FW_BUILD;
    d["protocol"] = PROTOCOL_VERSION;
    d["source"] = HW_SIMULATED ? "SIMULATED" : "REAL";
    {
      StateLock lock;
      JsonObject hw = d["hw"].to<JsonObject>();
      hw["measurement"] = HW_SIMULATED ? "SIMULATED" : "REAL";
      hw["contactor"] = HW_SIMULATED ? "SIMULATED" : "REAL";
      hw["rfid"] = RFID_BACKEND == RFID_MFRC522 ? "MFRC522" : "SIMULATED";
      hw["rfidReader"] = wb_.rfidReaderDescription();
      hw["rfidHealthy"] = !(wb_.faults() & F_RFID_READER);
      hw["cardsEnrolled"] = wb_.cards().count();
    }
    d["uptimeS"] = millis() / 1000;
    d["heapFree"] = ESP.getFreeHeap();
    const bool sta = WiFi.isConnected();
    d["ip"] = sta ? WiFi.localIP().toString() : WiFi.softAPIP().toString();
    d["wifiMode"] = sta ? "STA" : "AP";
    d["rssi"] = sta ? WiFi.RSSI() : 0;
    d["wsClients"] = ws_.count();
    d["telemetrySeq"] = seq_;
    sendJson(req, 200, d);
  });
  server_.on("/api/status", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    req->send(200, "application/json", telemetryJson());
  });
  server_.on("/api/measurements", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    JsonDocument t;
    {
      StateLock lock;
      protocol::telemetry(t, wb_, seq_, cs_.ctModel());
    }
    JsonDocument d;
    d["source"] = HW_SIMULATED ? "SIMULATED" : "REAL";
    d["measurements"] = t["measurements"];
    sendJson(req, 200, d);
  });
  server_.on("/api/session", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    JsonDocument d;
    {
      StateLock lock;
      const SessionRecord* s = wb_.activeSession();
      if (!s && wb_.sessionCount() > 0) s = wb_.sessionAt(0);
      if (s) protocol::session(d["session"].to<JsonObject>(), *s, true);
      else d["session"] = nullptr;
    }
    sendJson(req, 200, d);
  });
  server_.on("/api/sessions", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    JsonDocument d;
    {
      StateLock lock;
      JsonArray a = d["sessions"].to<JsonArray>();
      for (int k = 0; k < wb_.sessionCount(); k++) protocol::session(a.add<JsonObject>(), *wb_.sessionAt(k), false);
    }
    sendJson(req, 200, d);
  });
  server_.on("/api/events", HTTP_GET, [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
    JsonDocument d;
    {
      StateLock lock;
      JsonArray a = d["events"].to<JsonArray>();
      for (int k = 0; k < wb_.eventCount(); k++) protocol::event(a.add<JsonObject>(), *wb_.eventAt(k));
    }
    sendJson(req, 200, d);
  });

  // Remote control routes: refused with OFFLINE while the link is
  // OFFLINE/RECONNECTED (Run 6 comm-loss policy, WallboxController::remoteGate);
  // /api/charging/stop always passes (Run 7).
  auto post = [this](const char* uri, std::function<Reject()> fn) {
    server_.on(uri, HTTP_POST, [this, fn, uri](AsyncWebServerRequest* req) {
      if (offline(req)) return;
      Reject r;
      {
        StateLock lock;
        r = wb_.remoteGate(uri, "");
        if (r == Reject::None) r = fn();
      }
      lastPushMs_ = 0;
      sendResult(req, r);
    });
  };
  // START needs the authorization ID issued at ACCESS_GRANTED: {"authId":"…","id":"…"}.
  server_.on(
      "/api/charging/start", HTTP_POST,
      [this](AsyncWebServerRequest* req) {
    if (offline(req)) return;
        JsonDocument body;
        parseBody(req, body);  // empty body → no authId → rejected unless paused
        const char* id = body["id"] | "";
        Reject r;
        {
          StateLock lock;
          r = wb_.remoteGate("START_CHARGING", id);
          if (r == Reject::None)
            r = wb_.isDuplicateCommand(id, "START_CHARGING") ? Reject::Duplicate : wb_.startCharging(body["authId"] | "");
          if (r != Reject::None && r != Reject::Duplicate && r != Reject::Offline) wb_.logRejectedCommand("START_CHARGING", id, r);
        }
        lastPushMs_ = 0;
        sendResult(req, r);
      },
      nullptr, collectBody);
  post("/api/charging/stop", [this] { return wb_.stopCharging(); });
  post("/api/charging/pause", [this] { return wb_.pauseCharging(); });
  post("/api/charging/resume", [this] { return wb_.resumeCharging(); });
  post("/api/auth/request", [this] { return wb_.requestAuthorization(); });
  post("/api/fault/clear", [this] {
    if (sim_) sim_->clearAll();
    return wb_.clearFaults();
  });

  // ── Simulation hooks (simulated build only) ──
  auto simPost = [this](const char* uri, std::function<Reject(JsonDocument&)> fn) {
    server_.on(
        uri, HTTP_POST,
        [this, fn](AsyncWebServerRequest* req) {
      if (offline(req)) return;
          if (!sim_) return sendResult(req, Reject::Unsupported);
          JsonDocument body;
          parseBody(req, body);  // empty body allowed → defaults
          Reject r;
          {
            StateLock lock;
            r = fn(body);
          }
          lastPushMs_ = 0;
          sendResult(req, r);
        },
        nullptr, collectBody);
  };
  simPost("/api/rfid/simulate", [this](JsonDocument& b) {
    if (!sim_->rfid) return Reject::Unsupported;  // real MFRC522 build: present a real card
    sim_->rfid->present(b["authorized"] | true);
    return Reject::None;
  });
  simPost("/api/grid/simulate", [this](JsonDocument& b) {
    sim_->plant->setGrid(b["available"] | true);
    return Reject::None;
  });
  simPost("/api/fault/simulate", [this](JsonDocument& b) {
    return sim_->injectFault(b["fault"] | "", b["active"] | true) ? Reject::None : Reject::BadRequest;
  });
  simPost("/api/sim/offline", [this](JsonDocument& b) {
    suspend((b["seconds"] | 20) * 1000u);
    return Reject::None;
  });
  simPost("/api/sim/load", [this](JsonDocument& b) {
    sim_->plant->setDemandA(b["amps"] | 16.0f);
    return Reject::None;
  });

  server_.onNotFound([](AsyncWebServerRequest* req) { req->send(404, "application/json", "{\"ok\":false,\"reason\":\"NOT_FOUND\"}"); });
}
