#include "SerialConsole.h"

#include <ArduinoJson.h>
#include <Preferences.h>
#include <WiFi.h>

#include "../config.h"
#include "../util/Lock.h"
#include "ApiServer.h"
#include "Protocol.h"
#include "SimulationHooks.h"
#include "WifiManager.h"

void SerialConsole::loop() {
  while (Serial.available()) {
    const char c = Serial.read();
    if (c == '\r') continue;
    if (c == '\n') {
      String line = buf_;
      buf_ = "";
      line.trim();
      if (line.length()) execute(line);
    } else if (buf_.length() < 512) {
      buf_ += c;
    }
  }
}

// Splits `a "b c" d` into tokens, honouring double quotes.
static int tokenize(const String& s, String* out, int max) {
  int n = 0;
  String cur;
  bool q = false, any = false;
  for (size_t i = 0; i < s.length(); i++) {
    const char c = s[i];
    if (c == '"') { q = !q; any = true; continue; }
    if (c == ' ' && !q) {
      if (any && n < max) out[n++] = cur;
      cur = ""; any = false;
      continue;
    }
    cur += c; any = true;
  }
  if (any && n < max) out[n++] = cur;
  return n;
}

void SerialConsole::execute(String line) {
  if (line.startsWith("json ")) {
    JsonDocument in, ack;
    if (deserializeJson(in, line.substring(5)) != DeserializationError::Ok) {
      Serial.println("ERR bad json");
      return;
    }
    {
      StateLock lock;
      protocol::handleCommand(wb_, in, ack, /*remote=*/false);  // serial console is local
    }
    serializeJson(ack, Serial);
    Serial.println();
    return;
  }

  String t[4];
  const int n = tokenize(line, t, 4);
  const String cmd = t[0];

  if (cmd == "help") {
    Serial.println("commands: wifi \"<ssid>\" \"<password>\" | wifi clear | ip | status | json {...} |"
                   " net off <s> | card add [label]|list|del <i>|clear | rfid ok|deny|diag | tft health|glitch | grid on|off | fault <CODE> on|off | clear | load <A> | meter | meter raw [v|i|vw] | meter test ... | cal ? | cal v|i1 [ref] <x> | cal noise | cal thr ... | cal ct [reset] | house [sim <A>|invalid|off] [limit <A>] | uv [<stopV> <stopS> <resumeV> <resumeS>] | link | backup export | backup cfg|cal|card ... | selftest sensorfault|hang|panic | cal gate [<k> <hyst>|default] | reboot");
  } else if (cmd == "wifi" && n >= 2 && t[1] == "clear") {
    WifiManager::clearCredentials();
    Serial.println("OK credentials cleared, rebooting");
    delay(300);
    ESP.restart();
  } else if (cmd == "wifi" && n >= 3) {
    WifiManager::saveCredentials(t[1], t[2]);
    Serial.printf("OK saved ssid=\"%s\" password=%s, rebooting\n", t[1].c_str(), t[2].length() ? "(hidden)" : "(none)");
    delay(300);
    ESP.restart();
  } else if (cmd == "ip") {
    Serial.printf("IP %s  mode=%s  ssid=%s  ws://%s/ws\n", wifi_.ip().c_str(), wifi_.apMode() ? "AP" : "STA",
                  wifi_.ssid().c_str(), wifi_.ip().c_str());
  } else if (cmd == "status") {
    Serial.println(api_.telemetryJson());
  } else if (cmd == "net" && n >= 3 && t[1] == "off") {
    api_.suspend(t[2].toInt() * 1000u);
    Serial.println("OK api offline");
  } else if (cmd == "cloud" && n >= 2) {
    extern void cloudProvision(const String&, const String&);
    extern void cloudPair();
    extern void cloudStatus();
    extern void cloudClear();
    if (t[1] == "provision" && n >= 4) {
      cloudProvision(t[2], t[3]);
      Serial.println("OK provisioning (see [cloud] log)");
    } else if (t[1] == "pair") {
      cloudPair();
      Serial.println("OK requesting a pairing code");
    } else if (t[1] == "status") {
      cloudStatus();
    } else if (t[1] == "off") {
      cloudClear();
    } else {
      Serial.println("usage: cloud provision <https-url or http://LAN-IP:port> <registration-key> | cloud pair | cloud status | cloud off");
    }
  } else if ((cmd == "cal" || cmd == "CAL") && n >= 2) {
    // Calibration workflow (2026-11-17, implemented in smartcharge_wallbox.ino):
    //   cal ?                      factors, provenance, pin stats, states, thresholds
    //   cal v|i1 <factor>          GUARDED: refused on clipping / midpoint out / no or too small signal
    //   cal v|i1 ref <value>       factor = reference value / pin AC RMS (same guards)
    //   cal noise [seconds]        capture the idle noise floor (no load; for V: mains OFF)
    //   cal thr [?]                show thresholds | cal thr noac <V> | cal thr inoise <A> | cal thr default
    //   cal ct [?]                 active CT model + scale | cal ct reset  (back to SCT-013-100 100A/1V)
    extern bool meterCalCommand(const String* t, int n);
    String sub = t[1], arg = n >= 3 ? t[2] : String("");
    sub.toLowerCase();
    arg.toLowerCase();
    if (sub == "ct" && arg == "reset") {
      // F7: back to the fitted SCT-013-100 "100A/1V" (nominal 100 A/V). A stored
      // reference factor for i1 still overrides the nominal scale.
      StateLock lock;
      if (wb_.setConfig(nullptr, nullptr, cfg::kEvCtDefaultModel, nullptr) == Reject::None)
        Serial.printf("OK cal ct reset: model %s\n", cfg::kEvCtDefaultModel);
      else
        Serial.println("ERR cal ct reset rejected");
    }
    if (!meterCalCommand(t, n))
      Serial.println("ERR usage: cal ? | cal v|i1 <factor> | cal v|i1 ref <value> | cal noise [s] | "
                     "cal thr [?|noac <V>|inoise <A>|default] | cal ct [?|reset]");
  } else if (cmd == "house") {
    // house | house sim <A> | house sim invalid | house sim off | house limit <A>
    StateLock lock;
    if (n >= 3 && t[1] == "sim" && RELAY_LIVE) {
      Serial.println("ERR house sim is disabled in relay-live builds (live data only)");
    } else if (n >= 3 && t[1] == "sim") {
      if (t[2] == "off") wb_.setHouseSim(NAN, false);
      else if (t[2] == "invalid") wb_.setHouseSim(NAN, true);
      else wb_.setHouseSim(t[2].toFloat(), false);
      Serial.printf("OK house sim %s\n", t[2].c_str());
    } else if (n >= 3 && t[1] == "limit") {
      const Reject r = wb_.setHouseLimit(t[2].toFloat());
      if (r != Reject::None) Serial.println("ERR house limit must be 20..100 A");
    }
    const auto& lm = wb_.loadManager();
    Serial.printf("[house] LM=%s house=%.1f A limit=%.0f A resume<%.0f A src=%s pausedByLM=%d %s\n", wire(lm.state()),
                  lm.houseA(), wb_.config().houseLimitA, lm.resumeBelowA(), wb_.houseSimActive() ? "SIMULATED" : (HOUSE_CT_INSTALLED ? "CT" : "NONE (not installed)"),
                  wb_.pausedByLoadManager(), wb_.loadReason());
  } else if (cmd == "uv") {
    // uv  |  uv <stopV> <stopS> <resumeV> <resumeS>   (Run 6 undervoltage policy; stop must be > 190 V)
    StateLock lock;
    String u[5];
    if (tokenize(line, u, 5) == 5) {
      UvConfig c;
      c.stopBelowV = u[1].toFloat();
      c.stopAfterMs = (uint32_t)(u[2].toFloat() * 1000);
      c.resumeAtV = u[3].toFloat();
      c.resumeAfterMs = (uint32_t)(u[4].toFloat() * 1000);
      const char* why = UndervoltagePolicy::validate(c);
      if (why || wb_.setUndervoltage(c) != Reject::None) Serial.printf("ERR uv: %s\n", why ? why : "rejected");
    } else if (n >= 2) {
      Serial.println("ERR usage: uv <stopV> <stopS> <resumeV> <resumeS>   e.g. uv 195 10 200 30");
    }
    const UndervoltagePolicy& uv = wb_.undervoltage();
    const UvConfig& c = uv.config();
    Serial.printf("[uv] state=%s pause<%.1f V for %lu s, resume>=%.1f V for %lu s, protector trip %.0f V, pausedByUV=%d events=%lu\n",
                  uv.phase(), c.stopBelowV, (unsigned long)(c.stopAfterMs / 1000), c.resumeAtV,
                  (unsigned long)(c.resumeAfterMs / 1000), UndervoltagePolicy::kProtectorTripV, wb_.pausedByUndervoltage(),
                  (unsigned long)uv.events());
  } else if (cmd == "link") {
    StateLock lock;
    const CommLink& l = wb_.link();
    const OfflineBuffer& b = wb_.offlineBuffer();
    Serial.printf("[link] state=%s remoteCmds=%s expected app=%d cloud=%d outages=%lu syncs=%lu buffer=%d/%d samples (%d B, every %lu s) endedSessions=%d\n",
                  wire(l.state()), l.remoteCommandsAllowed() ? "ENABLED" : "REJECTED", l.expected(kChApp),
                  l.expected(kChCloud), (unsigned long)l.outages(), (unsigned long)l.syncs(),
                  b.count(), OfflineBuffer::kCapacity, OfflineBuffer::bytes(), (unsigned long)(b.intervalMs() / 1000),
                  b.sessionCount());
  } else if (cmd == "meter" && n >= 3 && t[1] == "test") {
    // tokenize() keeps 4 tokens; "meter test force <ch> <status>" has 5 → take the last word.
    const String a = t[2], b = n >= 4 ? t[3] : "";
    const String c = a == "force" ? line.substring(line.lastIndexOf(' ') + 1) : "";
    extern bool meterTest(const String&, const String&, const String&);
    if (!meterTest(a, b, c)) Serial.println("ERR usage: meter test vscale <x> | force <v|i1|i2> <mid|clip|flat> | off");
  } else if (cmd == "meter" && n >= 2 && t[1] == "raw") {
    extern void meterRaw(const String& ch);
    meterRaw(n >= 3 ? t[2] : String("v"));
  } else if (cmd == "meter") {
    extern void meterReport();
    meterReport();
  } else if (cmd == "selftest" && n >= 2) {
    extern bool selfTest(const String&);
    if (!selfTest(t[1])) Serial.println("ERR usage: selftest sensorfault|hang|panic");
  } else if (cmd == "reboot") {
    ESP.restart();
  } else if (cmd == "backup" && n >= 2 && t[1] == "export") {
    backupExport();
  } else if (cmd == "backup" && n >= 2 && (t[1] == "cfg" || t[1] == "cal" || t[1] == "card")) {
    backupImport(line);
  } else if (cmd == "card" && n >= 2 && t[1] == "add") {
    StateLock lock;
    wb_.armEnrollment(n >= 3 ? t[2].c_str() : "User");
    Serial.println("OK present the card now");
  } else if (cmd == "card" && n >= 2 && t[1] == "list") {
    StateLock lock;
    auto& c = wb_.cards();
    Serial.printf("reader: %s\n%d authorized card(s):\n", wb_.rfidReaderDescription(), c.count());
    for (int i = 0; i < c.count(); i++) {
      const char* u = c.at(i).uid;
      const size_t len = strlen(u);
      Serial.printf("  [%d] ..%s  %s\n", i, len > 5 ? u + len - 5 : u, c.at(i).label);
    }
  } else if (cmd == "card" && n >= 3 && t[1] == "del") {
    StateLock lock;
    Serial.println(wb_.cards().remove(t[2].toInt()) ? "OK removed" : "ERR no such index");
  } else if (cmd == "card" && n >= 2 && t[1] == "clear") {
    StateLock lock;
    wb_.cards().clear();
    Serial.println("OK all cards removed");
  } else if (cmd == "tft" && n >= 2 && (t[1] == "health" || t[1] == "glitch")) {
#if DISPLAY_TFT
    extern void requestDisplayHealthReport();
    extern void requestDisplayGlitchTest();
    if (t[1] == "health") requestDisplayHealthReport(); else requestDisplayGlitchTest();
    Serial.println(t[1] == "health" ? "OK display health report" : "OK display glitch test (panel SWRESET)");
#else
    Serial.println("ERR no display in this build (DISPLAY_TFT=0)");
#endif
  } else if (cmd == "rfid" && n >= 2 && t[1] == "diag") {
#if RFID_BACKEND == RFID_MFRC522
    extern void requestRfidDiagnostics();
    requestRfidDiagnostics();
    Serial.println("OK running MFRC522 diagnostic");
#else
    Serial.println("ERR RFID backend is SIMULATED (build with RFID_BACKEND=RFID_MFRC522)");
#endif  // v1.8.0: read-only, allowed in relay-live builds
  } else if (!sim_) {
    Serial.println("ERR simulation commands unavailable in real-hardware build");
  } else if (cmd == "wifi" && n >= 2 && t[1] == "scan") {
    const int found = WiFi.scanNetworks();
    Serial.printf("ESP32 sees %d network(s); own AP ssid=%s channel=%d txPower=%d (x0.25 dBm) clients=%d\n", found,
                  WiFi.softAPSSID().c_str(), WiFi.channel(), (int)WiFi.getTxPower(), WiFi.softAPgetStationNum());
    for (int i = 0; i < found; i++) Serial.printf("  %-24s ch%-2d %d dBm\n", WiFi.SSID(i).c_str(), WiFi.channel(i), WiFi.RSSI(i));
    WiFi.scanDelete();
  } else if (cmd == "rfid" && n >= 2) {
    if (!sim_->rfid) {
      Serial.println("ERR RFID backend is the real MFRC522 - present a physical card");
      return;
    }
    sim_->rfid->present(t[1] == "ok");
    Serial.println("OK card presented");
  } else if (cmd == "grid" && n >= 2) {
    sim_->plant->setGrid(t[1] == "on");
    Serial.printf("OK grid %s\n", t[1].c_str());
  } else if (cmd == "fault" && n >= 3) {
    Serial.println(sim_->injectFault(t[1].c_str(), t[2] == "on") ? "OK" : "ERR unknown fault code");
  } else if (cmd == "clear") {
    sim_->clearAll();
    StateLock lock;
    wb_.clearFaults();
    Serial.println("OK");
  } else if (cmd == "load" && n >= 2) {
    sim_->plant->setDemandA(t[1].toFloat());
    Serial.println("OK");
  } else {
    Serial.println("ERR unknown command (type help)");
  }
}

// ───────────────────────── Backup / restore (Run 5) ─────────────────────────
// `backup export` prints the Card Directory, the wallbox config and the sensor
// calibration as console lines that are themselves restore commands
// (tools/backup_restore.py replays them after a flash). Secrets are NOT
// exported: the Wi-Fi password (re-enter with tools/provision_wifi.py) and the
// cloud device secret (re-provision with `cloud provision`).

static uint32_t crc32Update(uint32_t c, const char* s) {
  c = ~c;
  for (; *s; s++) {
    c ^= (uint8_t)*s;
    for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u)));
  }
  return ~c;
}

void SerialConsole::backupExport() {
  uint32_t crc = 0;
  auto emit = [&crc](const String& l) {
    Serial.println(l);
    crc = crc32Update(crc, l.c_str());
  };
  Serial.printf("BACKUP-BEGIN v1 fw=%s\n", FW_VERSION);
  String out;
  {
    StateLock lock;
    const WallboxConfig& c = wb_.config();
    JsonDocument d;
    d["name"] = c.name;
    d["limitA"] = c.currentLimitA;
    d["autoStopWh"] = c.autoStopWh;
    d["ct"] = c.ct;
    d["houseLimA"] = c.houseLimitA;
    d["uvStopV"] = c.uv.stopBelowV;
    d["uvStopS"] = c.uv.stopAfterMs / 1000;
    d["uvResV"] = c.uv.resumeAtV;
    d["uvResS"] = c.uv.resumeAfterMs / 1000;
    // ArduinoJson 7 serializeJson(doc, String&) REPLACES the string content, so
    // serialize first, then prefix (1.6.0 emitted the JSON without "backup cfg ").
    String json;
    serializeJson(d, json);
    out = String("backup cfg ") + json;
  }
  emit(out);
  {
    Preferences p;
    p.begin("sensorcal", true);
    JsonDocument d;
    for (const char* k : {"v", "i1", "i2"}) {
      if (p.isKey(k)) d[k] = p.getFloat(k);
      const String sk = String(k) + "_src";
      if (p.isKey(sk.c_str())) d[sk] = p.getString(sk.c_str());
      const String gk = String(k) + "_g";  // guarded (verified) calibration flag (2026-11-17)
      if (p.isKey(gk.c_str())) d[gk] = p.getUChar(gk.c_str());
    }
    // Thresholds + captured noise floor (2026-11-17); absent = firmware defaults.
    for (const char* k : {"noacV", "icutA", "vnoise", "inoise"})
      if (p.isKey(k)) d[k] = p.getFloat(k);
    p.end();
    // ArduinoJson 7 serializeJson(doc, String&) REPLACES the string content, so
    // serialize first, then prefix (1.6.0 emitted the JSON without "backup cal ").
    String json;
    serializeJson(d, json);
    out = String("backup cal ") + json;
  }
  emit(out);
  int cards = 0;
  {
    StateLock lock;
    auto& cd = wb_.cards();
    cards = cd.count();
    for (int i = 0; i < cd.count(); i++) emit(String("backup card ") + cd.at(i).uid + " \"" + cd.at(i).label + "\"");
  }
  Serial.printf("# wifi ssid=\"%s\" (password NOT exported - re-enter with tools/provision_wifi.py if NVS was erased)\n",
                wifi_.ssid().c_str());
  Serial.println("# cloud device secret NOT exported - re-run `cloud provision` if NVS was erased");
  Serial.printf("BACKUP-END cards=%d crc=%08lx\n", cards, (unsigned long)crc);
}

void SerialConsole::backupImport(const String& line) {
  if (line.startsWith("backup cfg ")) {
    JsonDocument d;
    if (deserializeJson(d, line.substring(11)) != DeserializationError::Ok) {
      Serial.println("ERR backup cfg: bad json");
      return;
    }
    StateLock lock;
    const float limitA = d["limitA"] | cfg::kDefaultCurrentLimitA;
    const float autoStop = d["autoStopWh"] | 0.0f;
    wb_.setConfig(&limitA, &autoStop, d["ct"] | "", d["name"] | "");
    const float house = d["houseLimA"] | cfg::kDefaultHouseLimitA;
    wb_.setHouseLimit(house);
    if (!d["uvStopV"].isNull()) {  // backups from Run 5 firmware have no UV keys: keep the defaults
      UvConfig uv;
      uv.stopBelowV = d["uvStopV"] | cfg::kUvStopBelowV;
      uv.stopAfterMs = (d["uvStopS"] | (cfg::kUvStopAfterMs / 1000)) * 1000u;
      uv.resumeAtV = d["uvResV"] | cfg::kUvResumeAtV;
      uv.resumeAfterMs = (d["uvResS"] | (cfg::kUvResumeAfterMs / 1000)) * 1000u;
      if (wb_.setUndervoltage(uv) != Reject::None) Serial.println("WARN backup cfg: undervoltage values invalid, defaults kept");
    }
    Serial.println("OK backup cfg restored");
  } else if (line.startsWith("backup cal ")) {
    JsonDocument d;
    if (deserializeJson(d, line.substring(11)) != DeserializationError::Ok) {
      Serial.println("ERR backup cal: bad json");
      return;
    }
    Preferences p;
    p.begin("sensorcal", false);
    int n = 0;
    for (const char* k : {"v", "i1", "i2"}) {
      const float f = d[k] | NAN;
      if (f > 0 && f < 100000) { p.putFloat(k, f); n++; }
      const String sk = String(k) + "_src";
      if (d[sk].is<const char*>()) p.putString(sk.c_str(), d[sk].as<const char*>());
      const String gk = String(k) + "_g";
      if (!d[gk].isNull()) p.putUChar(gk.c_str(), (uint8_t)(d[gk] | 0));
    }
    for (const char* k : {"noacV", "icutA", "vnoise", "inoise"}) {
      const float f = d[k] | NAN;
      if (f >= 0 && f < 100000) p.putFloat(k, f);
    }
    p.end();
    Serial.printf("OK backup cal restored (%d factors; reboot to apply)\n", n);
  } else {
    String t[4];
    const int n = tokenize(line, t, 4);
    if (n < 3 || t[2].length() < 4 || t[2].length() >= sizeof(CardDirectory::Entry::uid)) {
      Serial.println("ERR usage: backup card <uid> \"<label>\"");
      return;
    }
    StateLock lock;
    const bool ok = wb_.cards().add(t[2].c_str(), n >= 4 ? t[3].c_str() : "User");
    Serial.println(ok ? "OK backup card restored" : "OK backup card already present (or directory full)");
  }
}
