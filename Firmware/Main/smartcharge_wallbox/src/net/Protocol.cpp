#include "Protocol.h"

#include <WiFi.h>
#include <time.h>

#include "../core/CommandOrigin.h"

bool meterCurrentCalibrated();  // smartcharge_wallbox.ino: car CT factor from a reference reading?
bool relayOutputHigh();          // smartcharge_wallbox.ino: actual coil-driver pin level
const char* relayBlockReason();  // smartcharge_wallbox.ino: coil interlock reason (NONE while ON)
uint32_t relayGuardTrips();      // smartcharge_wallbox.ino: esp_timer coil-guard trips since boot (v1.8.0)
void anomalyTelemetry(JsonObject o);  // smartcharge_wallbox.ino: edge-AI anomaly block (Run 3, advisory)
void stackTelemetry(JsonObject o);    // smartcharge_wallbox.ino: task stack high-water marks (Run 6)
// smartcharge_wallbox.ino: per-sensor pin statistics, calibration provenance,
// CT model / scale and thresholds (2026-11-17). Adds keys to the channel objects.
void sensorDetailTelemetry(JsonObject voltage, JsonObject current);

namespace protocol {

uint32_t epochNow() {
  const time_t t = time(nullptr);
  return t > 1700000000 ? (uint32_t)t : 0;
}

uint32_t epochAt(uint32_t atMs) {
  const uint32_t now = epochNow();
  if (!now) return 0;
  return now - (millis() - atMs) / 1000;
}

static void setNum(JsonObject o, const char* key, float v, int decimals) {
  if (isnan(v)) {
    o[key] = nullptr;  // not trustworthy → null, never 0
  } else {
    const float p = powf(10, decimals);
    o[key] = roundf(v * p) / p;
  }
}

void telemetry(JsonDocument& doc, const WallboxController& wb, uint32_t seq, const char* ctModel) {
  const auto& c = wb.config();
  const auto& m = wb.measurement();
  doc["v"] = PROTOCOL_VERSION;
  doc["type"] = "telemetry";
  doc["seq"] = seq;
  doc["ts"] = epochNow();

  JsonObject d = doc["device"].to<JsonObject>();
  d["id"] = c.deviceId;
  d["name"] = c.name;
  d["fw"] = FW_VERSION;
  d["rssi"] = WiFi.isConnected() ? WiFi.RSSI() : 0;
  d["uptimeS"] = millis() / 1000;
  {
    char boot[12];
    snprintf(boot, sizeof(boot), "%08lx", (unsigned long)wb.bootId());
    d["bootId"] = boot;  // changes on every ESP32 reboot
  }
  d["source"] = METER_BACKEND == METER_ADC ? "REAL" : "SIMULATED";  // where the measurements come from
  JsonObject hw = d["hw"].to<JsonObject>();  // additive: which subsystems are real
  hw["measurement"] = METER_BACKEND == METER_ADC ? "REAL" : "SIMULATED";
  hw["voltageSensor"] = METER_BACKEND != METER_ADC ? "SIMULATED" : (VOLTAGE_SENSOR_INSTALLED ? "ZMPT101B" : "NOT_INSTALLED");
  hw["contactor"] = RELAY_LIVE ? "INFERRED" : (HW_SIMULATED ? "SIMULATED" : "REAL");  // no aux contact
  if (DEMO_MODE) d["demo"] = true;  // v1.8.0 no-load contactor test build: outputs empty, NOT an EV charger, 60 s auto-stop
  d["product"] = FW_PRODUCT;
  hw["rfid"] = RFID_BACKEND == RFID_MFRC522 ? "MFRC522" : "SIMULATED";
  hw["relay"] = RELAY_HW_DISABLED ? "DISABLED" : (DEMO_MODE ? "GPIO12_DEMO" : "GPIO12");  // DISABLED: GPIO12 held LOW
  // Actual coil-driver output (software-reported pin level) and why it is OFF.
  hw["relayOutput"] = ::relayOutputHigh() ? "ON" : "OFF";
  hw["guardTrips"] = ::relayGuardTrips();  // v1.8.0: must stay 0 in normal operation
  hw["relayBlock"] = ::relayBlockReason();  // NONE | HW_DISABLED | LOGIC_OFF | FAULT | HEARTBEAT_LOST | ...
  if (METER_BACKEND == METER_ADC) hw["currentCal"] = ::meterCurrentCalibrated() ? "REFERENCE" : "NOMINAL";
  JsonObject conf = d["config"].to<JsonObject>();
  conf["currentLimitA"] = c.currentLimitA;
  conf["autoStopWh"] = c.autoStopWh;
  conf["ct"] = ctModel;
  {
    const UvConfig& uv = c.uv;
    JsonObject u = conf["undervoltage"].to<JsonObject>();
    u["stopBelowV"] = uv.stopBelowV;
    u["stopAfterS"] = uv.stopAfterMs / 1000;
    u["resumeAtV"] = uv.resumeAtV;
    u["resumeAfterS"] = uv.resumeAfterMs / 1000;
    u["protectorTripV"] = UndervoltagePolicy::kProtectorTripV;
  }
  conf["overvoltageV"] = cfg::kVoltageMaxV;
  ::stackTelemetry(d["stack"].to<JsonObject>());  // bytes never used per task (Run 6)

  JsonObject p = doc["power"].to<JsonObject>();
  // No voltage sensor: grid presence is NOT measured -> null (unavailable), never "true".
  if (VOLTAGE_MEASURED) p["grid"] = wb.gridAvailable();
  else p["grid"] = nullptr;
  p["gridMeasured"] = (bool)VOLTAGE_MEASURED;
  p["backup"] = wb.backupActive();
  {
    const UndervoltagePolicy& uv = wb.undervoltage();
    JsonObject u = p["undervoltage"].to<JsonObject>();
    u["state"] = wire(uv.state());   // OK | UNDERVOLTAGE
    u["phase"] = uv.phase();         // OK | LOW_PENDING | UNDERVOLTAGE | RECOVERING
    u["pausedByUV"] = wb.pausedByUndervoltage();
    u["sinceS"] = (millis() - uv.stateSinceMs()) / 1000;
  }

  JsonObject ch = doc["charging"].to<JsonObject>();
  ch["state"] = wire(wb.state());
  ch["contactor"] = wb.contactorFault() ? "FAULT" : (wb.contactorClosed() ? "CLOSED" : "OPEN");
  ch["rfid"] = wire(wb.rfidState());
  if (*wb.authId()) ch["authId"] = wb.authId();  // only while a START may be sent
  JsonArray faults = ch["faults"].to<JsonArray>();
  for (uint16_t f : kAllFaults) if (wb.faults() & f) faults.add(wire(static_cast<Fault>(f)));

  // Sensors (per channel since 2026-11-17, finding F1/F2). v1 fields kept:
  //   voltage / current : OK | INVALID | ERROR — now judged PER CHANNEL (a bad
  //                       current sensor no longer marks the voltage INVALID)
  //   invalidReason     : e.g. "V FLAT_AT_RAIL; I_car CLIPPING"
  // Additive: detail.voltage / detail.current = {state, valid, fault, ...}
  //   state: OK | NO_AC | NO_LOAD | STARTING | NOT_CALIBRATED | FLAT_SIGNAL |
  //          FLAT_AT_RAIL | MIDPOINT_OUT_OF_RANGE | CLIPPING | FREQ_OUT_OF_RANGE | SENSOR_ERROR
  //   powerValid: power / PF / energy computed (both channels valid)
  JsonObject s = doc["sensors"].to<JsonObject>();
  s["voltage"] = !VOLTAGE_MEASURED ? "NOT_INSTALLED"
                 : (wb.faults() & F_VOLTAGE_SENSOR) ? "ERROR" : (m.voltageValid ? "OK" : "INVALID");
  s["current"] = (wb.faults() & F_CURRENT_SENSOR) ? "ERROR" : (m.currentValid ? "OK" : "INVALID");
  if (m.invalidReason[0] && (!m.voltageValid || !m.currentValid)) s["invalidReason"] = m.invalidReason;
  s["powerValid"] = m.windowValid;
  {
    JsonObject det = s["detail"].to<JsonObject>();
    JsonObject dv = det["voltage"].to<JsonObject>();
    JsonObject di = det["current"].to<JsonObject>();
    dv["state"] = chv::wire(static_cast<chv::State>(m.voltageState));
    dv["valid"] = m.voltageValid;
    dv["fault"] = (wb.faults() & F_VOLTAGE_SENSOR) != 0;
    // fw 1.7.1: why the window is (not) mains; noise-equivalent volts only as a diagnostic.
    dv["mains"] = chv::wire(static_cast<chv::MainsReason>(m.mainsReason));  // OK | BELOW_THRESHOLD | NO_50HZ | NOT_SINE
    if (!isnan(m.vNoiseEquivalentV)) dv["noiseEquivalentV"] = roundf(m.vNoiseEquivalentV * 10) / 10.0f;
    di["state"] = chv::wire(static_cast<chv::State>(m.currentState));
    di["valid"] = m.currentValid;
    di["fault"] = (wb.faults() & F_CURRENT_SENSOR) != 0;
    ::sensorDetailTelemetry(dv, di);
  }

  JsonObject mm = doc["measurements"].to<JsonObject>();
  setNum(mm, "voltageV", m.voltageV, 1);
  // v1.8.0: below the noise gate the value is 0.0 A / 0 W (the flag stays for diagnostics);
  // an idle floor above 1.0 A is reported as "calibration required" (currentA null), never hidden.
  if (m.currentCalRequired) {
    mm["currentA"] = nullptr;
    setNum(mm, "powerW", m.powerW, 1);
    mm["currentCalibrationRequired"] = true;
  } else if (m.currentBelowNoiseFloor) {
    mm["currentA"] = 0.0f;
    mm["powerW"] = 0.0f;
    mm["currentBelowNoiseFloor"] = true;
  } else {
    setNum(mm, "currentA", m.currentA, 2);
    setNum(mm, "powerW", m.powerW, 1);
  }
  if (VOLTAGE_MEASURED) mm["energyWh"] = roundf(wb.energyWh() * 10) / 10.0f;
  else mm["energyWh"] = nullptr;  // energy needs voltage: unavailable without a voltage sensor
  setNum(mm, "frequencyHz", m.frequencyHz, 2);
  setNum(mm, "powerFactor", m.powerFactor, 3);

  // House load management (additive).
  {
    const auto& lm = wb.loadManager();
    JsonObject l = doc["loadManagement"].to<JsonObject>();
    l["state"] = wb.lmDisabled() && lm.state() == LmState::Unavailable ? "DISABLED" : wire(lm.state());
    setNum(l, "houseCurrentA", lm.state() == LmState::Unavailable || lm.houseA() < 0 ? NAN : lm.houseA(), 1);
    l["limitA"] = c.houseLimitA;
    l["resumeBelowA"] = lm.resumeBelowA();
    l["source"] = wb.houseSimActive() ? "SIMULATED" : (HOUSE_CT_INSTALLED ? "CT" : "NONE");
    l["pausedByLM"] = wb.pausedByLoadManager();
    if (*wb.loadReason()) l["reason"] = wb.loadReason();
  }

  ::anomalyTelemetry(doc["anomaly"].to<JsonObject>());  // additive

  // Communication link (Run 6 comm-loss policy, additive).
  {
    const CommLink& lk = wb.link();
    const OfflineBuffer& b = wb.offlineBuffer();
    JsonObject l = doc["link"].to<JsonObject>();
    l["state"] = wire(lk.state());  // ONLINE | OFFLINE | RECONNECTED
    l["remoteCommands"] = lk.remoteCommandsAllowed();
    l["sinceS"] = (millis() - lk.sinceMs()) / 1000;
    l["outages"] = lk.outages();
    JsonObject bb = l["buffer"].to<JsonObject>();
    bb["samples"] = b.count();
    bb["capacity"] = OfflineBuffer::kCapacity;
    bb["bytes"] = OfflineBuffer::bytes();
    bb["intervalS"] = b.intervalMs() / 1000;
    bb["endedSessions"] = b.sessionCount();
  }

  const SessionRecord* a = wb.activeSession();
  if (a) session(doc["session"].to<JsonObject>(), *a, false);
  else doc["session"] = nullptr;
}

void hello(JsonDocument& doc, const WallboxController& wb) {
  doc["v"] = PROTOCOL_VERSION;
  doc["type"] = "hello";
  doc["protocol"] = PROTOCOL_VERSION;
  JsonObject d = doc["device"].to<JsonObject>();
  d["id"] = wb.config().deviceId;
  d["name"] = wb.config().name;
  d["fw"] = FW_VERSION;
  d["source"] = HW_SIMULATED ? "SIMULATED" : "REAL";
  d["rfid"] = RFID_BACKEND == RFID_MFRC522 ? "MFRC522" : "SIMULATED";
  JsonArray caps = doc["capabilities"].to<JsonArray>();
  caps.add("pause");
  caps.add("autoStop");
  caps.add("sessions");
  caps.add("events");
}

void session(JsonObject o, const SessionRecord& s, bool withProfile) {
  const uint32_t now = millis();
  o["id"] = s.id;
  o["start"] = epochAt(s.startMs);
  o["startAgoS"] = (now - s.startMs) / 1000;
  o["durationS"] = s.durationMs(now) / 1000;
  if (s.ended) o["end"] = epochAt(s.endMs);
  if (s.ended) o["endAgoS"] = (now - s.endMs) / 1000;
  if (VOLTAGE_MEASURED) {
    o["energyWh"] = roundf(s.energyWh * 10) / 10.0f;
    o["avgPowerW"] = roundf(s.avgPowerW(now));
    o["peakPowerW"] = roundf(s.peakW);
  } else {  // no voltage sensor: energy / power unavailable, never 0
    o["energyWh"] = nullptr;
    o["avgPowerW"] = nullptr;
    o["peakPowerW"] = nullptr;
  }
  o["auth"] = "RFID";
  o["user"] = s.user;
  o["status"] = wire(s.status);
  if (s.nV) o["avgV"] = roundf(s.sumV / s.nV * 10) / 10.0f;
  if (s.nI) o["avgA"] = roundf(s.sumI / s.nI * 100) / 100.0f;
  if (s.nPf) o["avgPf"] = roundf(s.sumPf / s.nPf * 1000) / 1000.0f;
  if (s.nF) o["avgHz"] = roundf(s.sumF / s.nF * 100) / 100.0f;
  if (withProfile) {
    JsonObject p = o["profile"].to<JsonObject>();
    p["t0"] = epochAt(s.startMs);
    p["t0AgoS"] = (now - s.startMs) / 1000;
    p["dtS"] = s.profileStepS;
    JsonArray w = p["w"].to<JsonArray>();
    for (int k = 0; k < s.nProfile; k++) w.add(roundf(s.profile[k]));
  }
}

void event(JsonObject o, const EventRecord& e) {
  char id[12];
  snprintf(id, sizeof(id), "E-%lu", (unsigned long)e.id);
  o["id"] = id;
  o["ts"] = epochAt(e.atMs);
  o["agoS"] = (millis() - e.atMs) / 1000;
  o["kind"] = e.kind;
  o["severity"] = wire(e.severity);
  o["msg"] = e.msg;
}

void eventFrame(JsonDocument& doc, const EventRecord& e) {
  doc["v"] = PROTOCOL_VERSION;
  doc["type"] = "event";
  event(doc["event"].to<JsonObject>(), e);
}

void rfidFrame(JsonDocument& doc, const char* result, const char* user, const char* uid) {
  doc["v"] = PROTOCOL_VERSION;
  doc["type"] = "rfid";
  doc["ts"] = epochNow();
  doc["result"] = result;
  if (user) doc["user"] = user;
  if (uid) doc["uid"] = uid;
}

void offlineSync(JsonObject o, const WallboxController& wb) {
  const uint32_t now = millis();
  const OfflineBuffer& b = wb.offlineBuffer();
  o["outageS"] = wb.link().lastOutageMs() / 1000;
  o["intervalS"] = b.intervalMs() / 1000;
  o["dropped"] = b.dropped();
  JsonArray smp = o["samples"].to<JsonArray>();
  for (int k = 0; k < b.count(); k++) {
    const OfflineSample& x = b.at(k);
    JsonObject j = smp.add<JsonObject>();
    j["ageS"] = (now - x.atMs) / 1000;
    j["ts"] = epochAt(x.atMs);
    j["state"] = wire(static_cast<ChargingState>(x.state));
    if (x.voltageDv != 0xFFFF) j["voltageV"] = x.voltageDv / 10.0f;
    if (x.currentCa != -32768) j["currentA"] = x.currentCa / 100.0f;
    if (x.powerW != 0xFFFF) j["powerW"] = x.powerW;
    j["energyWh"] = roundf(x.energyWh * 10) / 10.0f;
    j["contactor"] = (x.flags & 1) != 0;
    if (x.flags & 2) j["undervoltage"] = true;
  }
  JsonArray ses = o["sessions"].to<JsonArray>();
  for (int k = 0; k < b.sessionCount(); k++) {
    const SessionRecord* s = wb.findSession(b.sessionId(k));
    if (s) session(ses.add<JsonObject>(), *s, false);
  }
  JsonArray ev = o["events"].to<JsonArray>();
  if (b.firstEventId()) {
    for (int k = wb.eventCount() - 1; k >= 0; k--) {  // oldest first
      const EventRecord* e = wb.eventAt(k);
      if (e->id >= b.firstEventId()) event(ev.add<JsonObject>(), *e);
    }
  }
}

static void reply(JsonDocument& ack, const char* id, Reject r) {
  ack["v"] = PROTOCOL_VERSION;
  ack["type"] = "ack";
  if (id) ack["id"] = id;
  ack["ok"] = r == Reject::None;
  if (r != Reject::None) ack["reason"] = wire(r);
}

void handleCommand(WallboxController& wb, JsonDocument& in, JsonDocument& ack, bool remote) {
  const char* id = in["id"] | "";
  const char* cmd = in["cmd"] | "";
  JsonObject args = in["args"];

  if (strcmp(in["type"] | "", "cmd") != 0 || !*cmd) return reply(ack, id, Reject::BadRequest);

  const bool mutating = strncmp(cmd, "GET_", 4) != 0;
  // Comm-loss policy: remote control is refused until the link is ONLINE again,
  // except STOP, which is always accepted (Run 7). Checked before the duplicate
  // cache, so a refused ID is not consumed.
  if (mutating && remote && wb.remoteGate(cmd, id) != Reject::None) return reply(ack, id, Reject::Offline);
  // AI-originated commands ("ai-" IDs from the backend) are advisory: they may
  // only STOP / PAUSE. Never START, RESUME, CLEAR_FAULTS or configuration.
  if (mutating && origin::refuse(id, cmd)) {
    wb.logRejectedCommand(cmd, id, Reject::NotAuthorized);
    return reply(ack, id, Reject::NotAuthorized);
  }
  if (mutating && wb.isDuplicateCommand(id, cmd)) return reply(ack, id, Reject::Duplicate);

  Reject r = Reject::None;
  if (!strcmp(cmd, "REQUEST_AUTHORIZATION")) r = wb.requestAuthorization();
  else if (!strcmp(cmd, "CANCEL_AUTHORIZATION")) r = wb.cancelAuthorization();
  else if (!strcmp(cmd, "START_CHARGING")) r = wb.startCharging(args["authId"] | "");
  else if (!strcmp(cmd, "STOP_CHARGING")) r = wb.stopCharging();
  else if (!strcmp(cmd, "PAUSE_CHARGING")) r = wb.pauseCharging();
  else if (!strcmp(cmd, "RESUME_CHARGING")) r = wb.resumeCharging();
  else if (!strcmp(cmd, "CLEAR_FAULTS")) r = wb.clearFaults();
  else if (!strcmp(cmd, "SET_CONFIG")) {
    // Undervoltage policy (Run 6): any subset of the four values; the rest keep
    // their current value. Validated FIRST: an invalid value (e.g. stop <= 190 V)
    // rejects the whole command (UNKNOWN) and nothing is changed.
    const float uvStop = args["undervoltageStopV"] | NAN, uvStopS = args["undervoltageStopS"] | NAN;
    const float uvRes = args["undervoltageResumeV"] | NAN, uvResS = args["undervoltageResumeS"] | NAN;
    const bool uvArgs = !(isnan(uvStop) && isnan(uvStopS) && isnan(uvRes) && isnan(uvResS));
    UvConfig uv = wb.config().uv;
    if (!isnan(uvStop)) uv.stopBelowV = uvStop;
    if (!isnan(uvStopS)) uv.stopAfterMs = uvStopS > 0 ? (uint32_t)(uvStopS * 1000) : 0;
    if (!isnan(uvRes)) uv.resumeAtV = uvRes;
    if (!isnan(uvResS)) uv.resumeAfterMs = uvResS > 0 ? (uint32_t)(uvResS * 1000) : 0;
    if (uvArgs && UndervoltagePolicy::validate(uv)) {
      r = wb.setUndervoltage(uv);  // logs the reason, returns BadRequest
    } else {
      float limit = args["currentLimitA"] | NAN, autoStop = args["autoStopWh"] | NAN;
      r = wb.setConfig(isnan(limit) ? nullptr : &limit, isnan(autoStop) ? nullptr : &autoStop,
                       args["ct"] | (const char*)nullptr, args["name"] | (const char*)nullptr);
      const float houseLimit = args["houseLimitA"] | NAN;
      if (r == Reject::None && !isnan(houseLimit)) r = wb.setHouseLimit(houseLimit);
      if (r == Reject::None && uvArgs) r = wb.setUndervoltage(uv);
    }
  } else if (!strcmp(cmd, "GET_STATUS") || !strcmp(cmd, "GET_MEASUREMENTS")) {
    reply(ack, id, Reject::None);
    JsonDocument t;
    telemetry(t, wb, 0, wb.config().ct);
    ack["data"] = t;
    return;
  } else if (!strcmp(cmd, "GET_SESSIONS")) {
    reply(ack, id, Reject::None);
    const int limit = args["limit"] | 50;
    JsonArray list = ack["data"]["sessions"].to<JsonArray>();
    for (int k = 0; k < wb.sessionCount() && k < limit; k++) {
      const SessionRecord* s = wb.sessionAt(k);
      if (s->ended) session(list.add<JsonObject>(), *s, false);
    }
    return;
  } else if (!strcmp(cmd, "GET_SESSION")) {
    const SessionRecord* s = wb.findSession(args["id"] | "");
    if (!s) return reply(ack, id, Reject::BadRequest);
    reply(ack, id, Reject::None);
    session(ack["data"]["session"].to<JsonObject>(), *s, true);
    return;
  } else if (!strcmp(cmd, "GET_EVENTS")) {
    reply(ack, id, Reject::None);
    const int limit = args["limit"] | 50;
    JsonArray list = ack["data"]["events"].to<JsonArray>();
    for (int k = 0; k < wb.eventCount() && k < limit; k++) event(list.add<JsonObject>(), *wb.eventAt(k));
    return;
  } else {
    r = Reject::Unsupported;
  }
  if (r != Reject::None) wb.logRejectedCommand(cmd, id, r);
  reply(ack, id, r);
}

}  // namespace protocol
