#include "WifiManager.h"

#include <ESPmDNS.h>
#include <Preferences.h>
#include <WiFi.h>
#include <time.h>

#include "../config.h"

bool WifiManager::saveCredentials(const String& ssid, const String& pass) {
  Preferences p;
  if (!p.begin("wifi", false)) return false;
  p.putString("ssid", ssid);
  p.putString("pass", pass);
  p.end();
  return true;
}

void WifiManager::clearCredentials() {
  Preferences p;
  p.begin("wifi", false);
  p.clear();
  p.end();
}

void WifiManager::begin() {
  Preferences p;
  p.begin("wifi", true);
  ssid_ = p.getString("ssid", "");
  pass_ = p.getString("pass", "");
  p.end();

  WiFi.persistent(false);
  WiFi.setHostname(cfg::kHostname);
  if (ssid_.length() && connectStation(20000)) {
    startServices();
    return;
  }
  startAp();
  startServices();
}

bool WifiManager::connectStation(uint32_t timeoutMs) {
  Serial.printf("[wifi] connecting to \"%s\" ...\n", ssid_.c_str());
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.begin(ssid_.c_str(), pass_.c_str());
  const uint32_t t0 = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - t0 < timeoutMs) delay(250);
  if (WiFi.status() != WL_CONNECTED) {
    Serial.printf("[wifi] could not join \"%s\" (status %d)\n", ssid_.c_str(), WiFi.status());
    return false;
  }
  ap_ = false;
  Serial.printf("[wifi] CONNECTED  ssid=%s  ip=%s  rssi=%d dBm  gw=%s\n", ssid_.c_str(),
                WiFi.localIP().toString().c_str(), WiFi.RSSI(), WiFi.gatewayIP().toString().c_str());
  configTime(0, 0, "pool.ntp.org", "time.google.com");  // UTC; app localizes
  return true;
}

void WifiManager::startAp() {
  WiFi.mode(WIFI_AP);
  WiFi.softAP(cfg::kApSsid, cfg::kApPassword);
  ap_ = true;
  Serial.printf("[wifi] ACCESS POINT  ssid=%s  ip=%s\n", cfg::kApSsid, WiFi.softAPIP().toString().c_str());
  Serial.println("[wifi] No station credentials. Provision with:  wifi \"<ssid>\" \"<password>\"");
}

void WifiManager::startServices() {
  if (servicesStarted_) return;
  servicesStarted_ = true;
  if (MDNS.begin("smartcharge")) MDNS.addService("http", "tcp", cfg::kHttpPort);
}

void WifiManager::loop() {
  // In AP fallback with stored credentials, retry the station network periodically.
  if (ap_ && ssid_.length() && millis() - lastRetryMs_ > 60000) {
    lastRetryMs_ = millis();
    WiFi.mode(WIFI_AP_STA);
    WiFi.begin(ssid_.c_str(), pass_.c_str());
  }
  if (ap_ && WiFi.status() == WL_CONNECTED) {
    Serial.printf("[wifi] station link up: %s\n", WiFi.localIP().toString().c_str());
    WiFi.softAPdisconnect(true);
    WiFi.mode(WIFI_STA);
    ap_ = false;
    configTime(0, 0, "pool.ntp.org", "time.google.com");
  }
}

bool WifiManager::stationConnected() const { return !ap_ && WiFi.status() == WL_CONNECTED; }
String WifiManager::ip() const { return ap_ ? WiFi.softAPIP().toString() : WiFi.localIP().toString(); }
String WifiManager::ssid() const { return ap_ ? String(cfg::kApSsid) : ssid_; }
