#pragma once
// Which backend URLs the cloud link may use — pure C++ (no Arduino), host-tested
// in test/test_lan_url.
//
//   https://<any host>          TLS, server certificate verified against the bundled roots (unchanged)
//   http://<private IPv4>[:port]  PLAIN HTTP, only for a backend on the same local network
//                               (the defense/demo laptop): 10.0.0.0/8, 172.16.0.0/12,
//                               192.168.0.0/16. The device secret then travels unencrypted on
//                               that LAN — acceptable for a demo on a private Wi-Fi only.
//   anything else (http to a public host or a hostname, other schemes) is refused.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

namespace lanurl {

enum class Kind : uint8_t { Https, LanHttp, Refused };

/// Parses dotted IPv4 "a.b.c.d" from s up to ':' '/' or end. Returns false if not an IPv4 literal.
inline bool parseIpv4(const char* s, uint8_t out[4]) {
  for (int k = 0; k < 4; k++) {
    if (*s < '0' || *s > '9') return false;
    int v = 0, digits = 0;
    while (*s >= '0' && *s <= '9') {
      v = v * 10 + (*s - '0');
      if (++digits > 3 || v > 255) return false;
      s++;
    }
    out[k] = (uint8_t)v;
    if (k < 3) {
      if (*s != '.') return false;
      s++;
    }
  }
  return *s == 0 || *s == ':' || *s == '/';
}

inline bool isPrivateIpv4(const uint8_t ip[4]) {
  return ip[0] == 10 || (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) || (ip[0] == 192 && ip[1] == 168);
}

inline Kind classify(const char* url) {
  if (!url) return Kind::Refused;
  if (strncmp(url, "https://", 8) == 0) return url[8] ? Kind::Https : Kind::Refused;
  if (strncmp(url, "http://", 7) != 0) return Kind::Refused;
  uint8_t ip[4];
  if (!parseIpv4(url + 7, ip)) return Kind::Refused;
  return isPrivateIpv4(ip) ? Kind::LanHttp : Kind::Refused;
}

inline const char* wire(Kind k) {
  switch (k) {
    case Kind::Https: return "HTTPS";
    case Kind::LanHttp: return "LAN_HTTP";
    case Kind::Refused: return "REFUSED";
  }
  return "REFUSED";
}

}  // namespace lanurl
