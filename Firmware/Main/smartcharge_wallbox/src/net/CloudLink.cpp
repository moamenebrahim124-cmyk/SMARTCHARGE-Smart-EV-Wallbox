#include "CloudLink.h"

#include <ArduinoJson.h>
#include <HTTPClient.h>
#include <NetworkClientSecure.h>
#include <Preferences.h>
#include <WiFi.h>

#include "../core/WallboxController.h"
#include "../util/Lock.h"
#include "CloudRootCa.h"
#include "LanUrl.h"
#include "Protocol.h"

namespace {
constexpr uint32_t kMinPollMs = 1000, kMaxPollMs = 15000, kMaxBackoffMs = 30000;
constexpr uint32_t kPairCodeMs = 10 * 60 * 1000;

class Guard {
 public:
  explicit Guard(SemaphoreHandle_t m) : m_(m) { xSemaphoreTake(m_, portMAX_DELAY); }
  ~Guard() { xSemaphoreGive(m_); }

 private:
  SemaphoreHandle_t m_;
};
}  // namespace

void CloudLink::begin() {
  mu_ = xSemaphoreCreateMutex();
  Preferences p;
  p.begin("cloud", true);
  url_ = p.getString("url", "");
  secret_ = p.getString("secret", "");
  p.end();
  {
    StateLock lock;
    deviceId_ = wb_.config().deviceId;
  }
  configured_ = url_.length() && secret_.length() == 64;
  Serial.printf("[cloud] %s\n", configured_ ? ("configured: " + url_).c_str()
                                           : "not configured (serial: cloud provision <url> <registration-key>)");
  xTaskCreatePinnedToCore(taskMain, "cloud", 12288, this, 1, nullptr, 1);
}

void CloudLink::requestProvision(const String& url, const String& key) {
  Guard g(mu_);
  provUrl_ = url;
  provKey_ = key;
  wantProvision_ = true;
}

void CloudLink::requestPairCode() {
  Guard g(mu_);
  wantPair_ = true;
}

void CloudLink::clearConfig() {
  Preferences p;
  p.begin("cloud", false);
  p.clear();
  p.end();
  configured_ = false;
  online_ = false;
  Serial.println("[cloud] configuration cleared");
}

void CloudLink::printStatus() {
  Serial.printf("[cloud] configured=%d online=%d url=%s device=%s syncs=%lu failures=%lu poll=%lums wifi=%s\n",
                configured_, online_, url_.c_str(), deviceId_.c_str(), (unsigned long)syncs_,
                (unsigned long)failures_, (unsigned long)pollMs_, WiFi.status() == WL_CONNECTED ? "STA" : "no-STA");
}

String CloudLink::pairCode() const {
  if (!pairCode_[0] || (int32_t)(millis() - pairUntilMs_) > 0) return "";
  return String(pairCode_);
}

void CloudLink::taskMain(void* self) { static_cast<CloudLink*>(self)->run(); }

void CloudLink::run() {
  uint32_t backoff = 2000;
  for (;;) {
    bool doProv, doPair;
    {
      Guard g(mu_);
      doProv = wantProvision_;
      doPair = wantPair_;
      wantProvision_ = wantPair_ = false;
    }
    const bool sta = WiFi.status() == WL_CONNECTED;
    if (doProv) {
      if (!sta) Serial.println("[cloud] provision: no internet Wi-Fi (configure station Wi-Fi first: wifi \"<ssid>\" \"<password>\")");
      else provision();
    }
    if (doPair) {
      if (!configured_ || !sta) Serial.println("[cloud] pair: not provisioned or no internet Wi-Fi");
      else sendPairCode();
    }
    if (!configured_ || !sta) {
      online_ = false;
      vTaskDelay(pdMS_TO_TICKS(1000));
      continue;
    }
    if (sync()) {
      backoff = 2000;
      bool more;
      {
        Guard g(mu_);
        more = ackCount_ > 0;
      }
      if (!more) {  // Run 6: RECONNECTED -> deliver the buffered data right away
        StateLock lock;
        more = wb_.offlineSyncPending();
      }
      vTaskDelay(pdMS_TO_TICKS(more ? 200 : pollMs_));
    } else {
      vTaskDelay(pdMS_TO_TICKS(backoff));
      backoff = min<uint32_t>(backoff * 2, kMaxBackoffMs);
    }
  }
}

int CloudLink::post(const char* path, const String& body, String& response, const char* extraHeader,
                    const char* extraValue) {
  // https: TLS with certificate verification (internet backend). http: ONLY to a
  // private LAN IPv4 (demo/defense laptop backend) - see LanUrl.h. Anything else refused.
  const lanurl::Kind kind = lanurl::classify(url_.c_str());
  if (kind == lanurl::Kind::Refused) return -2;
  NetworkClientSecure tls;
  NetworkClient plain;
  HTTPClient http;
  http.setConnectTimeout(8000);
  http.setTimeout(8000);
  if (kind == lanurl::Kind::Https) {
    tls.setCACert(kCloudRootCAs);  // verify the server certificate chain
    tls.setTimeout(8);
    if (!http.begin(tls, url_ + path)) return -1;
  } else {
    plain.setTimeout(8);
    if (!http.begin(plain, url_ + path)) return -1;
  }
  http.addHeader("Content-Type", "application/json");
  if (secret_.length()) http.addHeader("Authorization", "Device " + deviceId_ + ":" + secret_);
  if (extraHeader) http.addHeader(extraHeader, extraValue);
  const int code = http.POST(body);
  response = code > 0 ? http.getString() : String();
  http.end();
  return code;
}

void CloudLink::addAck(const String& ackJson) {
  Guard g(mu_);
  if (ackCount_ < (int)(sizeof(acks_) / sizeof(acks_[0]))) acks_[ackCount_++] = ackJson;
}

bool CloudLink::sync() {
  // Request: latest telemetry + acknowledgements of executed commands.
  String body;
  int sentAcks = 0;
  bool sentOffline = false;
  {
    JsonDocument req, tele;
    {
      StateLock lock;
      protocol::telemetry(tele, wb_, ++seq_, wb_.config().ct);
      // Run 6 comm-loss policy: first sync after an outage carries the buffer.
      if (wb_.offlineSyncPending()) {
        protocol::offlineSync(req["offline"].to<JsonObject>(), wb_);
        sentOffline = true;
      }
    }
    req["telemetry"] = tele;
    JsonArray acks = req["acks"].to<JsonArray>();
    {
      Guard g(mu_);
      for (int i = 0; i < ackCount_; i++) {
        JsonDocument a;
        if (deserializeJson(a, acks_[i]) == DeserializationError::Ok) acks.add(a);
      }
      sentAcks = ackCount_;
    }
    serializeJson(req, body);
  }
  String resp;
  const int code = post("/api/device/sync", body, resp);
  if (code != 200) {
    failures_++;
    online_ = false;
    Serial.printf("[cloud] sync failed: HTTP %d\n", code);
    return false;
  }
  {
    Guard g(mu_);  // acknowledged: drop the ones we sent (new ones may have arrived)
    for (int i = sentAcks; i < ackCount_; i++) acks_[i - sentAcks] = acks_[i];
    ackCount_ -= sentAcks;
  }
  syncs_++;
  if (!online_) Serial.println("[cloud] online");
  online_ = true;
  lastOkMs_ = millis();

  JsonDocument res;
  const bool parsed = deserializeJson(res, resp) == DeserializationError::Ok;
  if (!parsed) {
    if (sentOffline) {
      StateLock lock;
      wb_.markLinkSynced();
    }
    return true;
  }
  pollMs_ = constrain((uint32_t)(res["pollMs"] | 10000), kMinPollMs, kMaxPollMs);
  const double serverNow = res["now"] | 0.0;
  for (JsonObject c : res["commands"].as<JsonArray>()) {
    const char* id = c["id"] | "";
    const char* cmd = c["cmd"] | "";
    const double expiresAt = c["expiresAt"] | 0.0;
    JsonDocument ack;
    ack["id"] = id;
    if (!*id || !*cmd) continue;
    if (expiresAt <= serverNow) {  // stale command: never executed
      ack["ok"] = false;
      ack["reason"] = "EXPIRED";
      wb_.logRejectedCommand(cmd, id, Reject::BadRequest);
    } else {
      JsonDocument in, out;
      in["v"] = PROTOCOL_VERSION;
      in["type"] = "cmd";
      in["id"] = id;
      in["cmd"] = cmd;
      if (!c["args"].isNull()) in["args"] = c["args"];
      {
        StateLock lock;
        protocol::handleCommand(wb_, in, out);  // same checks as local commands
      }
      ack["ok"] = out["ok"] | false;
      if (!(out["ok"] | false)) ack["reason"] = out["reason"] | "REJECTED";
      if (!out["data"].isNull()) ack["data"] = out["data"];
      Serial.printf("[cloud] cmd %s id=%s -> %s\n", cmd, id, (out["ok"] | false) ? "ok" : (const char*)(out["reason"] | "rejected"));
    }
    String a;
    serializeJson(ack, a);
    addAck(a);
  }
  // Commands in this response were handled while the link was still
  // OFFLINE/RECONNECTED (rejected with OFFLINE by the gate). Only now, after the
  // buffer was accepted, remote commands are enabled again.
  if (sentOffline) {
    StateLock lock;
    wb_.markLinkSynced();
  }
  return true;
}

bool CloudLink::provision() {
  // Device secret generated on the device (never leaves it except to register).
  char secret[65];
  for (int i = 0; i < 8; i++) snprintf(secret + i * 8, 9, "%08lx", (unsigned long)esp_random());
  String savedUrl = url_, savedSecret = secret_;
  String prov;
  {
    Guard g(mu_);
    url_ = provUrl_;
    prov = provKey_;
    provKey_ = "";
  }
  while (url_.endsWith("/")) url_.remove(url_.length() - 1);
  if (lanurl::classify(url_.c_str()) == lanurl::Kind::Refused) {
    Serial.printf("[cloud] provision REFUSED: %s (use https://, or http:// only to a private LAN IPv4)\n", url_.c_str());
    url_ = savedUrl;
    return false;
  }
  if (lanurl::classify(url_.c_str()) == lanurl::Kind::LanHttp)
    Serial.println("[cloud] NOTE: plain HTTP to a local-network backend (demo laptop): not encrypted, private Wi-Fi only");
  secret_ = "";  // registration is authenticated by the registration key, not a device secret
  JsonDocument d;
  d["deviceId"] = deviceId_;
  d["secret"] = secret;
  {
    StateLock lock;
    d["name"] = wb_.config().name;
  }
  String body, resp;
  serializeJson(d, body);
  const int code = post("/api/device/register", body, resp, "X-Registration-Key", prov.c_str());
  if (code != 200) {
    Serial.printf("[cloud] provision FAILED: HTTP %d %s\n", code, resp.c_str());
    url_ = savedUrl;
    secret_ = savedSecret;
    return false;
  }
  secret_ = secret;
  Preferences p;
  p.begin("cloud", false);
  p.putString("url", url_);
  p.putString("secret", secret_);
  p.end();
  configured_ = true;
  Serial.printf("[cloud] provisioned: %s as %s\n", url_.c_str(), deviceId_.c_str());
  return true;
}

bool CloudLink::sendPairCode() {
  char code[9];
  snprintf(code, sizeof(code), "%08lu", (unsigned long)(esp_random() % 100000000UL));
  String resp;
  const int r = post("/api/device/pair-code", String("{\"code\":\"") + code + "\"}", resp);
  if (r != 200) {
    Serial.printf("[cloud] pair code FAILED: HTTP %d\n", r);
    return false;
  }
  {
    Guard g(mu_);
    memcpy(pairCode_, code, sizeof(pairCode_));
    pairUntilMs_ = millis() + kPairCodeMs;
  }
  Serial.printf("[cloud] PAIRING CODE %c%c%c%c-%c%c%c%c (valid 10 min, single use; also on the display)\n", code[0],
                code[1], code[2], code[3], code[4], code[5], code[6], code[7]);
  return true;
}
