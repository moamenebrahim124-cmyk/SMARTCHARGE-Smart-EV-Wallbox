// Host tests: which backend URLs the ESP32 cloud link may use (net/LanUrl.h).
#include <cstdio>

#include "net/LanUrl.h"

static int failures = 0, checks = 0;
#define CHECK(cond)                                                 \
  do {                                                              \
    ++checks;                                                       \
    if (!(cond)) {                                                  \
      ++failures;                                                   \
      std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); \
    }                                                               \
  } while (0)

int main() {
  using lanurl::Kind;
  using lanurl::classify;
  // HTTPS: always allowed (certificate verified by the cloud link)
  CHECK(classify("https://example.neon.tech") == Kind::Https);
  CHECK(classify("https://10.0.0.5:8443") == Kind::Https);
  CHECK(classify("https://") == Kind::Refused);
  // Plain HTTP only to private LAN IPv4
  CHECK(classify("http://10.199.95.247:8787") == Kind::LanHttp);
  CHECK(classify("http://192.168.1.20:8787") == Kind::LanHttp);
  CHECK(classify("http://172.16.0.9") == Kind::LanHttp);
  CHECK(classify("http://172.31.255.254:80/") == Kind::LanHttp);
  // Refused
  CHECK(classify("http://172.32.0.1:8787") == Kind::Refused);   // outside 172.16/12
  CHECK(classify("http://8.8.8.8:8787") == Kind::Refused);      // public IP
  CHECK(classify("http://example.com") == Kind::Refused);       // hostname over plain HTTP
  CHECK(classify("http://laptop.local:8787") == Kind::Refused); // hostnames not resolved / not allowed
  CHECK(classify("http://192.168.1.300") == Kind::Refused);     // invalid octet
  CHECK(classify("http://192.168.1") == Kind::Refused);         // incomplete
  CHECK(classify("http://192.168.1.5.6") == Kind::Refused);     // trailing junk
  CHECK(classify("ftp://192.168.1.5") == Kind::Refused);
  CHECK(classify("") == Kind::Refused);
  CHECK(classify(nullptr) == Kind::Refused);
  std::printf("%s  backend URL rule: https anywhere, http only to 10/8, 172.16/12, 192.168/16\n", failures ? "FAIL" : "PASS");
  std::printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
