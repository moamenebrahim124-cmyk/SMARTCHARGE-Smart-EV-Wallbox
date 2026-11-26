#pragma once
// Wi-Fi: station mode with credentials stored in NVS (provisioned over the
// serial console — never hard-coded in source). Falls back to a local
// access point when no credentials are stored or the network is unreachable.

#include <Arduino.h>

class WifiManager {
 public:
  void begin();
  void loop();
  bool stationConnected() const;
  bool apMode() const { return ap_; }
  String ip() const;
  String ssid() const;

  static bool saveCredentials(const String& ssid, const String& pass);
  static void clearCredentials();

 private:
  bool connectStation(uint32_t timeoutMs);
  void startAp();
  void startServices();
  bool ap_ = false;
  bool servicesStarted_ = false;
  uint32_t lastRetryMs_ = 0;
  String ssid_, pass_;
};
