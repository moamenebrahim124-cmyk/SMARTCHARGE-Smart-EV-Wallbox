// Host test (Run 5): EV current-sensor model is one config value; only
// voltage-output SCT-013 variants (internal burden) are accepted.
//   g++ -std=c++14 -I../../smartcharge_wallbox/src test_ct_config.cpp -o t && ./t
#include <cmath>
#include <cstdio>
#include <cstring>

#include "config.h"

static int fails = 0, checks = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) fails++;
  std::printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

int main() {
  check(std::strcmp(cfg::kEvCtDefaultModel, "SCT-013-100") == 0, "default EV CT model = SCT-013-100 (user-confirmed 100A/1V)");
  check(cfg::ctNominalAPerV("SCT-013-100") == 100.0f, "SCT-013-100: 100 A per V RMS (internal burden)");
  check(cfg::kCarCtNominalAPerV == cfg::ctNominalAPerV(cfg::kEvCtDefaultModel), "pin nominal == default model scale");
  check(cfg::ctNominalAPerV("SCT-013-050") == 50.0f && cfg::ctNominalAPerV("SCT-013-030") == 30.0f, "other voltage-output variants");
  check(cfg::ctNominalAPerV("SCT-013-000") == 0.0f, "SCT-013-000 (50 mA current output, external burden) rejected");
  check(cfg::ctNominalAPerV("") == 0.0f && cfg::ctNominalAPerV(nullptr) == 0.0f && cfg::ctNominalAPerV("SCT-013-1000") == 0.0f,
        "unknown models rejected (exact match)");
  // ADC signal at the charger settings: 16-20 A -> 0.16-0.20 V RMS -> 0.45-0.57 V p-p (sine).
  const float v16 = 16.0f / cfg::kCarCtNominalAPerV, v20 = 20.0f / cfg::kCarCtNominalAPerV;
  check(std::fabs(v16 - 0.16f) < 1e-6f && std::fabs(v20 - 0.20f) < 1e-6f, "16-20 A = 0.16-0.20 V RMS at the pin");
  check(std::fabs(2 * std::sqrt(2.0f) * v16 - 0.4525f) < 1e-3f && std::fabs(2 * std::sqrt(2.0f) * v20 - 0.5657f) < 1e-3f,
        "= 0.45-0.57 V peak-to-peak around the bias");
  // Thresholds above the estimated noise floor (0.2-0.3 A).
  check(cfg::kCtPersistA >= 0.3f && cfg::kNoLoadCurrentA > cfg::kCtPersistA, "CT persistence 0.3 A <= no-load 0.5 A");
  check(cfg::kHouseCtPin == 36 && HOUSE_CT_INSTALLED == 0, "no house CT installed (GPIO36 unused)");
  std::printf("\n%d checks, %d failure(s)\n", checks, fails);
  return fails ? 1 : 0;
}
