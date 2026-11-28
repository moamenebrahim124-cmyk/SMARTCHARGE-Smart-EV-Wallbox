// SmartCharge wallbox — ESP32 integration firmware.
//
// Proves App ↔ local Wi-Fi ↔ real ESP32 ↔ protocol v1 before the physical
// sensors/actuators are connected.
//
// SAFETY: measurement is real (METER_ADC) or simulated (METER_SIMULATED).
// GPIO12 drives the relay that switches ONLY the contactor COIL (never the EV
// current). With RELAY_HW_DISABLED=1 (default) GPIO12 is held LOW at all times:
// no RFID/app/cloud START can switch the relay or the mains contactor. Relay-live
// builds (DEMO_MODE / MAINS_COMMISSIONED, see src/config.h) energize the coil only
// through RelayLogic + CoilInterlock, and contain no simulation hooks.

#include <Arduino.h>
#include <ArduinoJson.h>

#include "src/config.h"
#include "src/core/WallboxController.h"
#include "src/metering/MeasurementEngine.h"
#include "src/util/QuietBus.h"
#include "src/net/ApiServer.h"
#include "src/net/Protocol.h"
#include "src/net/SerialConsole.h"
#include "src/net/SimulationHooks.h"
#include "src/net/WifiManager.h"
#include "src/net/CloudLink.h"
#include "src/sim/SimulatedHardware.h"
#include "src/ui/DisplayUi.h"
#include "src/hal/RelayContactor.h"
#include "src/hal/RelayController.h"
#if METER_BACKEND == METER_ADC
#include "src/hal/AdcSensors.h"
#endif
#if RFID_BACKEND == RFID_MFRC522
#include "src/hal/Mfrc522RfidReader.h"
#endif
#include "src/util/Lock.h"
#include <esp_partition.h>
#include "src/anomaly/AnomalyTask.h"  // Run 3 edge-AI anomaly detector (advisory)

// Partition scheme guard (Run 5): the build must use min_spiffs (sketch.yaml).
#if !defined(ARDUINO_PARTITION_min_spiffs) && !defined(ALLOW_ANY_PARTITION)
#error "Build with --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs (see sketch.yaml and Edge AI/Hardware_BringUp.md)"
#endif

#if !HW_SIMULATED
// HW_SIMULATED=0 would need a real contactor-feedback (auxiliary contact) and power-path input; neither exists.
// The real drivers in use are hal/AdcSensors.h (METER_ADC), hal/RelayController.h and hal/Mfrc522RfidReader.*.
// (hal/RealHardware.h, an uncompiled skeleton with pins = -1, was removed on 2026-11-17 - finding F11.)
#error "HW_SIMULATED=0 is not supported: no contactor auxiliary contact / power-path sensing is fitted."
#endif

// ── Hardware ──
static SimulatedPlant plant;                                // contactor feedback + power path (simulated)
#if METER_BACKEND == METER_ADC
static AdcVoltageSensor voltageSensor;                      // REAL ZMPT101B, GPIO35
static AdcCurrentSensor currentSensor(cfg::kCarCtPin, "i1", "i1_src", cfg::kCarCtNominalAPerV, "SCT-013-100");
#if HOUSE_CT_INSTALLED
static AdcCurrentSensor houseSensor(cfg::kHouseCtPin, "i2", "i2_src", cfg::kHouseCtNominalAPerV, "SCT-013-100");
static AdcCurrentSensor* const houseSensorPtr = &houseSensor;
#else
static AdcCurrentSensor* const houseSensorPtr = nullptr;  // no house CT: GPIO36 is never read
#endif
static SimulatedVoltageSensor* const simVoltage = nullptr;
static SimulatedCurrentSensor* const simCurrent = nullptr;
#else
static SimulatedVoltageSensor voltageSensor(plant);
static SimulatedCurrentSensor currentSensor(plant);
static SimulatedVoltageSensor* const simVoltage = &voltageSensor;
static SimulatedCurrentSensor* const simCurrent = &currentSensor;
#endif
static SimulatedContactor simContactor(plant);  // default build only; relay-live builds infer feedback from the coil output
static bool gMeterTestActive = false;            // `meter test` injection active (coil interlock input)
static uint32_t gRelayLowAtMs = 0;  // v1.8.0 boot log
static RelayController relay;                              // relay GPIO12 (hard-disabled when RELAY_HW_DISABLED)
static RelayDrivenContactor contactor(simContactor, relay);  // contactor feedback stays simulated
static SimulatedPowerSupply powerSupply(plant);
#if RFID_BACKEND == RFID_MFRC522
static Mfrc522RfidReader rfid;  // REAL reader (SPI, 3.3 V)
static SimulationHooks simHooks{&plant, simVoltage, simCurrent, &simContactor, nullptr};
#else
static SimulatedRfid rfid;      // software cards for CI / e2e tests
static SimulationHooks simHooks{&plant, simVoltage, simCurrent, &simContactor, &rfid};
#endif

// ── Application ──
#if METER_BACKEND == METER_ADC
static MeasurementEngine metering(voltageSensor, currentSensor, houseSensorPtr);

// Serial console `cal` / `meter` hooks (see SerialConsole).
static AdcChannel* calChannel(const String& key) {
  if (key == "v") return VOLTAGE_SENSOR_INSTALLED ? &voltageSensor.channel() : nullptr;  // no ZMPT fitted
  if (key == "i1") return &currentSensor.channel();
  if (key == "i2") return houseSensorPtr ? &houseSensorPtr->channel() : nullptr;
  return nullptr;
}
bool meterCurrentCalibrated() { return currentSensor.channel().calibrated(); }
// Legacy unguarded setter (kept for callers that restore known factors, e.g. i2).
bool meterSetCal(const String& key, float value) {
  AdcChannel* c = calChannel(key);
  return c && c->setFactor(value);
}

// ── Sensor thresholds (2026-11-17): NVS "sensorcal" noacV / icutA ──
static void loadSensorThresholds() {
  Preferences p;
  p.begin("sensorcal", true);
  const float noac = p.isKey("noacV") ? p.getFloat("noacV") : cfg::kNoAcDefaultV;
  const float icut = p.isKey("icutA") ? p.getFloat("icutA") : cfg::kCtPersistA;
  const float gk = p.isKey("gk") ? p.getFloat("gk") : ctnf::kGateSigmaDefault;
  const float gh = p.isKey("gh") ? p.getFloat("gh") : ctnf::kGateHystDefault;
  p.end();
  metering.setGate(gk >= ctnf::kGateSigmaMin && gk <= ctnf::kGateSigmaMax ? gk : ctnf::kGateSigmaDefault,
                   gh >= ctnf::kGateHystMin && gh <= ctnf::kGateHystMax ? gh : ctnf::kGateHystDefault);
  metering.setNoAcBelowV(noac >= 0 && noac <= cfg::kNoAcMaxV ? noac : cfg::kNoAcDefaultV);
  metering.setCurrentCutoffA(icut >= 0 && icut <= cfg::kCurrentCutoffMaxA ? icut : cfg::kCtPersistA);
}
static void saveSensorThreshold(const char* key, float v) {
  Preferences p;
  p.begin("sensorcal", false);
  if (isnan(v)) {
    if (p.isKey(key)) p.remove(key);
  } else {
    p.putFloat(key, v);
  }
  p.end();
}

static const char* chState(uint8_t st) { return chv::wire(static_cast<chv::State>(st)); }

void meterReport() {
  const char* names[3] = {"V      ", "I_car  ", "I_house"};
  const char* keys[3] = {"v", "i1", "i2"};
  const Measurement m = metering.latest();
  for (int k = 0; k < 3; k++) {
    AdcChannel* c = calChannel(keys[k]);
    if (!c) {
      Serial.printf("[meter] %s not installed (%s=0) - value UNAVAILABLE\n", names[k],
                    k == 0 ? "VOLTAGE_SENSOR_INSTALLED" : "HOUSE_CT_INSTALLED");
      continue;
    }
    const auto& s = c->stats();
    const char* st = k == 0 ? chState(m.voltageState) : (k == 1 ? chState(m.currentState) : AdcChannel::wire(c->state()));
    Serial.printf("[meter] %s GPIO%d %-22s state %-21s min %6.0f max %6.0f mean %7.1f mV  ac %6.2f mV rms -> %8.2f %s  factor %.3f (%s)\n",
                  names[k], c->pin(), AdcChannel::wire(c->state()), st, s.minMv, s.maxMv, s.meanMv, s.acRmsMv,
                  s.acRmsMv / 1000.0f * c->factor(), k == 0 ? "V" : "A", c->factor(), c->calSource());
    if (k == 0 && m.voltageState == static_cast<uint8_t>(chv::State::NoAc))
      Serial.printf("[meter] V       NO AC (mains check: %s): the value above is pin noise x factor, reported as 0 V\n",
                    chv::wire(static_cast<chv::MainsReason>(m.mainsReason)));
  }
  Serial.printf("[meter] CT model %s nominal %.0f A/V (1 V rms = %.0f A), i1 %s\n", currentSensor.ctModel(),
                cfg::ctNominalAPerV(currentSensor.ctModel()), cfg::ctNominalAPerV(currentSensor.ctModel()),
                currentSensor.channel().calSource());
  Serial.printf("[meter] thresholds: no-AC below %.1f V, current noise cut-off %.2f A (persistence %d windows); grid present >= %.0f V\n",
                metering.noAcBelowV(), metering.currentCutoffA(), cfg::kCtPersistWindows, cfg::kGridPresentVrms);
  Serial.printf("[meter] quiet bus: RFID/TFT held off during sampling, %lu window(s) sampled without the gate (quiet misses)\n",
                (unsigned long)quietBus().quietMisses());
  if (MeasurementEngine::noiseFilterEnabled())
    Serial.printf("[meter] CT noise filter ON: boot zero %s, offset %.1f mV; 50 Hz filter floor %.3f A, gate OFF %.2f / ON %.2f A%s%s\n",
                  ctnf::wire(metering.zeroState()), metering.zeroOffsetMv(), metering.idleMeanA(), metering.gateOffA(),
                  metering.gateOnA(), m.currentBelowNoiseFloor ? " - below the noise floor (shown as 0.0 A)" : "",
                  m.currentCalRequired ? " - CALIBRATION REQUIRED (floor > 1.0 A)" : "");
  else
    Serial.println("[meter] CT noise filter OFF (CT_NOISE_FILTER=0)");
  if (VOLTAGE_SENSOR_INSTALLED && !voltageSensor.channel().verified())
    Serial.println("[meter] voltage calibration: PENDING PHYSICAL VERIFICATION (factor not set by the guarded `cal v` command)");
  if (!currentSensor.channel().calibrated())
    Serial.println("[meter] current calibration: NOMINAL (uncalibrated) - verify with a known load (`cal i1 ref <A>`)");
}

// ── Noise-floor capture: `cal noise [s]` (non-blocking, pumped from loop()) ──
struct NoiseCapture {
  bool active = false;
  uint32_t untilMs = 0, lastWin = 0;
  int n = 0;
  double v2 = 0, i2 = 0;
  float vMax = 0, iMax = 0;
  bool vSignal = false;
};
static NoiseCapture gNoise;

static void noisePump() {
  if (!gNoise.active) return;
  if (metering.windows() != gNoise.lastWin) {
    gNoise.lastWin = metering.windows();
    const auto vs = voltageSensor.channel().stats();
    const auto is = currentSensor.channel().stats();
    if (!isnan(vs.acRmsMv) && !isnan(is.acRmsMv)) {
      gNoise.v2 += (double)vs.acRmsMv * vs.acRmsMv;
      gNoise.i2 += (double)is.acRmsMv * is.acRmsMv;
      gNoise.vMax = max(gNoise.vMax, vs.acRmsMv);
      gNoise.iMax = max(gNoise.iMax, is.acRmsMv);
      if (vs.acRmsMv / 1000.0f * voltageSensor.channel().factor() >= cfg::kGridPresentVrms) gNoise.vSignal = true;
      gNoise.n++;
    }
  }
  if ((int32_t)(millis() - gNoise.untilMs) < 0) return;
  gNoise.active = false;
  if (gNoise.n < 3) {
    Serial.println("ERR cal noise: not enough windows");
    return;
  }
  const float vN = sqrt(gNoise.v2 / gNoise.n), iN = sqrt(gNoise.i2 / gNoise.n);
  const float vF = voltageSensor.channel().factor(), iF = currentSensor.channel().factor();
  Serial.printf("[noise] %d windows. V pin %.2f mV rms (max %.2f) = %.1f V | I_car pin %.2f mV rms (max %.2f) = %.2f A\n",
                gNoise.n, vN, gNoise.vMax, vN / 1000 * vF, iN, gNoise.iMax, iN / 1000 * iF);
  if (gNoise.vSignal) {
    Serial.println("[noise] V: mains appears PRESENT - voltage noise floor NOT captured (repeat with mains OFF)");
  } else {
    saveSensorThreshold("vnoise", vN);
    Serial.printf("[noise] suggested: cal thr noac %.0f   (3x V noise, max %.0f V)\n",
                  min(cfg::kNoAcMaxV, chv::suggestThreshold(vN, vF)), cfg::kNoAcMaxV);
  }
  saveSensorThreshold("inoise", iN);
  const float sug = chv::suggestThreshold(iN, iF);
  Serial.printf("[noise] suggested: cal thr inoise %.2f   (3x I noise; valid only if NO current flowed)\n", sug);
  if (sug > cfg::kCurrentCutoffMaxA)
    Serial.printf("[noise] WARNING: I noise %.1f mV rms is too high for a usable cut-off (max %.1f A). Fix grounding/wiring "
                  "(star ground, short shielded CT lead) before calibrating current.\n",
                  iN, cfg::kCurrentCutoffMaxA);
  Serial.println("[noise] measured floors saved to NVS (vnoise / inoise); thresholds NOT changed - use `cal thr ...`");
}

// Guarded calibration: refuse unless the channel signal is clean.
static void calGuarded(const String& key, bool fromRef, float x) {
  AdcChannel* c = calChannel(key);
  if (!c) {
    Serial.println(key == "v"    ? "ERR cal v: no voltage sensor installed (VOLTAGE_SENSOR_INSTALLED=0)"
                   : key == "i2" ? "ERR cal i2: house CT not installed (HOUSE_CT_INSTALLED=0)"
                                 : "ERR cal: channel must be v, i1 or i2");
    return;
  }
  const bool isV = key == "v";
  const auto s = c->stats();
  const float minSig = isV ? cfg::kCalMinSignalVMv : cfg::kCalMinSignalIMv;
  const chv::CalRefusal r =
      chv::calibrationGuard(s.minMv, s.maxMv, s.meanMv, s.acRmsMv, minSig, MeasurementEngine::limits());
  if (r != chv::CalRefusal::None) {
    Serial.printf("ERR cal %s refused: %s (min %.0f max %.0f mean %.1f mV, ac %.1f mV rms; need min > %.0f, max < %.0f, "
                  "mean %.0f-%.0f, ac >= %.0f mV)\n",
                  key.c_str(), chv::wire(r), s.minMv, s.maxMv, s.meanMv, s.acRmsMv, cfg::kAdcClipLowMv, cfg::kAdcClipHighMv,
                  cfg::kAdcMidLowMv, cfg::kAdcMidHighMv, minSig);
    return;
  }
  const float factor = fromRef ? x * 1000.0f / s.acRmsMv : x;
  // Plausibility of the factor itself (typo guard).
  // i1: the configured EV CT model; i2 (house main CT): SCT-013-100 nominal 100 A/V.
  const float nominalI = key == "i2" ? cfg::kHouseCtNominalAPerV : cfg::ctNominalAPerV(currentSensor.ctModel());
  const float lo = isV ? 200.0f : nominalI * 0.5f, hi = isV ? 3000.0f : nominalI * 1.5f;
  if (!(factor >= lo && factor <= hi)) {
    Serial.printf("ERR cal %s refused: factor %.3f outside plausible %.0f-%.0f%s\n", key.c_str(), factor, lo, hi,
                  isV ? " (ZMPT101B ~ 230 V / 0.26 V)" : " (+-50 % of the CT nominal scale)");
    return;
  }
  if (!c->setFactor(factor, true)) {
    Serial.println("ERR cal: could not store factor");
    return;
  }
  Serial.printf("OK cal %s = %.4f (reference, GUARDED, saved to NVS); pin %.2f mV rms -> %.2f %s\n", key.c_str(), factor,
                s.acRmsMv, s.acRmsMv / 1000.0f * factor, isV ? "V" : "A");
  meterReport();
}

// `cal ...` (SerialConsole delegates here). `cal ct reset` itself is executed by
// the SerialConsole (it owns the controller); this prints the result.
// `meter raw`: one window of GPIO35 pin samples (mV) for offline analysis (FFT).
// `meter raw i` / `meter raw v`: one published window exactly as it entered the
// pipeline: pin mV (= sample / factor), real timestamps, and the pipeline's own
// result for that window. Read-only diagnostics (no thresholds, no relay).
static MeasurementEngine::RawSnapshot gRawCopy;  // 6.4 KB: never on the stack
bool rawSnapshotJson(const String& ch, String& out) {
  if (!metering.copyRawSnapshot(gRawCopy)) return false;
  const bool cur = ch != "v";
  AdcChannel& c = cur ? currentSensor.channel() : voltageSensor.channel();
  const float f = c.factor() > 0 ? c.factor() : 1.0f;
  const float* x = cur ? gRawCopy.i : gRawCopy.v;
  out.reserve(9000);
  out = "{\"ch\":\"";
  out += cur ? "i1" : "v";
  out += "\",\"pin\":" + String(c.pin()) + ",\"factor\":" + String(f, 3) + ",\"cal\":\"" + c.calSource() +
         "\",\"window\":" + String(gRawCopy.window) + ",\"n\":" + String(gRawCopy.n) +
         ",\"irmsCalcA\":" + String(gRawCopy.irmsCalcA, 4) + ",\"currentA\":" +
         (isnan(gRawCopy.currentA) ? String("null") : String(gRawCopy.currentA, 4)) +
         ",\"vrmsCalc\":" + String(gRawCopy.vrmsCalc, 3) + ",\"mv\":[";
  for (uint32_t k = 0; k < gRawCopy.n; k++) {
    if (k) out += ',';
    out += String(lroundf(x[k] * 1000.0f / f));
  }
  out += "],\"tUs\":[";
  for (uint32_t k = 0; k < gRawCopy.n; k++) {
    if (k) out += ',';
    out += String(gRawCopy.tUs[k]);
  }
  out += "]}";
  return true;
}

void meterRaw(const String& ch) {
  if (ch == "i" || ch == "i1" || ch == "vw") {
    String js;
    if (!rawSnapshotJson(ch == "vw" ? String("v") : String("i"), js)) {
      Serial.println("[rawjson] ERR no snapshot yet");
      return;
    }
    Serial.print("[rawjson] ");
    Serial.println(js);
    return;
  }
  static uint16_t buf[cfg::kWindowSamples];
  const uint32_t n = voltageSensor.channel().copySamples(buf, cfg::kWindowSamples);
  Serial.printf("[raw] v dtUs=%lu n=%lu:", (unsigned long)cfg::kSampleIntervalUs, (unsigned long)n);
  for (uint32_t k = 0; k < n; k++) Serial.printf("%s%u", k ? "," : "", buf[k]);
  Serial.println();
}

bool meterCalCommand(const String* t, int n) {
  String a = t[1];
  a.toLowerCase();
  if (a == "?") {
    meterReport();
    return true;
  }
  if (a == "noise") {
    const float secs = constrain(n >= 3 ? t[2].toFloat() : 10.0f, 2.0f, 120.0f);
    gNoise = NoiseCapture();
    gNoise.active = true;
    gNoise.untilMs = millis() + (uint32_t)(secs * 1000);
    gNoise.lastWin = metering.windows();
    Serial.printf("[noise] capturing %.0f s - NO load on the CT; mains OFF for the voltage floor...\n", secs);
    return true;
  }
  if (a == "gate") {  // v1.8.0: `cal gate` | `cal gate <k> <hyst>` | `cal gate default`
    if (n >= 3 && t[2] == "default") {
      saveSensorThreshold("gk", NAN);
      saveSensorThreshold("gh", NAN);
      metering.setGate(ctnf::kGateSigmaDefault, ctnf::kGateHystDefault);
    } else if (n >= 4) {
      const float k = t[2].toFloat(), h = t[3].toFloat();
      if (!(k >= ctnf::kGateSigmaMin && k <= ctnf::kGateSigmaMax && h >= ctnf::kGateHystMin && h <= ctnf::kGateHystMax)) {
        Serial.printf("ERR cal gate <k %.0f-%.0f> <hyst %.2f-%.2f>\n", ctnf::kGateSigmaMin, ctnf::kGateSigmaMax,
                      ctnf::kGateHystMin, ctnf::kGateHystMax);
        return true;
      }
      metering.setGate(k, h);
      saveSensorThreshold("gk", k);
      saveSensorThreshold("gh", h);
    }
    Serial.printf("[gate] %s idle n=%d mean=%.3f A sigma=%.3f A max=%.3f A | k=%.1f hyst=%.2f | ON %.2f A OFF %.2f A%s\n",
                  MeasurementEngine::noiseFilterEnabled() ? ctnf::wire(metering.zeroState()) : "FILTER_OFF",
                  metering.idleWindows(), metering.idleMeanA(), metering.idleSigmaA(), metering.idleMaxA(),
                  metering.gateK(), metering.gateHyst(), metering.gateOnA(), metering.gateOffA(),
                  MeasurementEngine::noiseFilterEnabled() ? "" : " (CT_NOISE_FILTER=0: gate not applied)");
    return true;
  }
  if (a == "thr") {
    String b = n >= 3 ? t[2] : String("?");
    b.toLowerCase();
    if (b == "noac" && n >= 4) {
      const float v = t[3].toFloat();
      if (!(v >= 0 && v <= cfg::kNoAcMaxV)) {
        Serial.printf("ERR cal thr noac: 0-%.0f V\n", cfg::kNoAcMaxV);
        return true;
      }
      metering.setNoAcBelowV(v);
      saveSensorThreshold("noacV", v);
    } else if (b == "inoise" && n >= 4) {
      const float v = t[3].toFloat();
      if (!(v >= 0 && v <= cfg::kCurrentCutoffMaxA)) {
        Serial.printf("ERR cal thr inoise: 0-%.1f A\n", cfg::kCurrentCutoffMaxA);
        return true;
      }
      metering.setCurrentCutoffA(v);
      saveSensorThreshold("icutA", v);
    } else if (b == "default") {
      saveSensorThreshold("noacV", NAN);
      saveSensorThreshold("icutA", NAN);
      metering.setNoAcBelowV(cfg::kNoAcDefaultV);
      metering.setCurrentCutoffA(cfg::kCtPersistA);
    } else if (b != "?") {
      return false;
    }
    Preferences p;
    p.begin("sensorcal", true);
    const bool hv = p.isKey("vnoise"), hi = p.isKey("inoise");
    const float vn = hv ? p.getFloat("vnoise") : NAN, in = hi ? p.getFloat("inoise") : NAN;
    const bool sv = p.isKey("noacV"), si = p.isKey("icutA");
    p.end();
    Serial.printf("[cal] thresholds: noac %.1f V (%s) | inoise %.2f A (%s) | measured noise V %.2f mV, I %.2f mV (nan = not captured)\n",
                  metering.noAcBelowV(), sv ? "set" : "default", metering.currentCutoffA(), si ? "set" : "default", vn, in);
    return true;
  }
  if (a == "ct") {
    Serial.printf("[cal] CT model %s nominal %.0f A/V, i1 factor %.3f (%s)%s\n", currentSensor.ctModel(),
                  cfg::ctNominalAPerV(currentSensor.ctModel()), currentSensor.channel().factor(),
                  currentSensor.channel().calSource(),
                  currentSensor.channel().calibrated() ? " - a reference factor overrides the nominal scale" : "");
    return true;
  }
  if (a == "v" || a == "i1" || a == "i2") {  // all guarded (i2 = house CT, HOUSE_CT_INSTALLED=1 only)
    if (n >= 4 && t[2] == "ref") {
      calGuarded(a, true, t[3].toFloat());
      return true;
    }
    if (n >= 3 && t[2] != "ref") {
      calGuarded(a, false, t[2].toFloat());
      return true;
    }
    return false;
  }
  return false;
}

void sensorDetailTelemetry(JsonObject v, JsonObject i) {
  auto put = [](JsonObject o, AdcChannel& c) {
    const auto s = c.stats();
    if (!isnan(s.meanMv)) {
      o["minMv"] = roundf(s.minMv);
      o["maxMv"] = roundf(s.maxMv);
      o["meanMv"] = roundf(s.meanMv * 10) / 10.0f;
      o["acRmsMv"] = roundf(s.acRmsMv * 100) / 100.0f;
    }
    o["factor"] = roundf(c.factor() * 1000) / 1000.0f;
    o["cal"] = c.calSource();  // REFERENCE | REFERENCE_UNVERIFIED | NOMINAL | NONE
    o["pin"] = c.pin();
  };
  if (VOLTAGE_SENSOR_INSTALLED) {
    put(v, voltageSensor.channel());
    v["sensor"] = "ZMPT101B";
  } else {
    v["sensor"] = "NOT_INSTALLED";  // no ZMPT fitted: no pin stats, no factor, no values
    v["cal"] = "NONE";
  }
  v["noAcBelowV"] = metering.noAcBelowV();
  put(i, currentSensor.channel());
  i["sensor"] = "SCT-013";
  i["model"] = currentSensor.ctModel();
  i["nominalAPerV"] = cfg::ctNominalAPerV(currentSensor.ctModel());
  i["noiseCutoffA"] = metering.currentCutoffA();
  if (MeasurementEngine::noiseFilterEnabled()) {  // CT_NOISE_FILTER=1 (metering/CtNoiseFloor.h)
    JsonObject nf = i["noiseFilter"].to<JsonObject>();
    nf["zero"] = ctnf::wire(metering.zeroState());  // COLLECTING | OK | REJECTED_HIGH
    if (!isnan(metering.zeroOffsetMv())) nf["zeroOffsetMv"] = roundf(metering.zeroOffsetMv() * 10) / 10.0f;
    if (!isnan(metering.noiseFloorA())) nf["noiseFloorA"] = roundf(metering.noiseFloorA() * 100) / 100.0f;
    nf["deadbandA"] = roundf(metering.deadbandA() * 100) / 100.0f;
    // v1.8.0 statistical gate (CtNoiseFloor.h): idle statistics + thresholds.
    nf["method"] = "50 Hz + h3/h5/h7 over whole cycles; F=max(mean+k*sigma, maxIdle, 0.05) capped 1.0 A; T_off=F, T_on=min(F*(1+hyst),1.0)";
    nf["idleWindows"] = metering.idleWindows();
    {
      const ctnf::FloorStats fs = metering.floorStats();
      nf["captures"] = fs.captures;
      nf["lastCapture"] = fs.valid ? (fs.fromBoot ? "BOOT" : "IDLE_RECAPTURE") : "COLLECTING";
      if (fs.valid) nf["captureAgeS"] = (millis() - fs.atMs) / 1000;
      nf["calibrationRequired"] = ctnf::calibrationRequired(fs, metering.gateK());
    }
    if (!isnan(metering.idleMeanA())) nf["idleMeanA"] = roundf(metering.idleMeanA() * 1000) / 1000.0f;
    if (!isnan(metering.idleSigmaA())) nf["idleSigmaA"] = roundf(metering.idleSigmaA() * 1000) / 1000.0f;
    nf["idleMaxA"] = roundf(metering.idleMaxA() * 1000) / 1000.0f;
    nf["k"] = metering.gateK();
    nf["hysteresis"] = metering.gateHyst();
    nf["onA"] = roundf(metering.gateOnA() * 100) / 100.0f;
    nf["offA"] = roundf(metering.gateOffA() * 100) / 100.0f;
    nf["belowNoiseFloor"] = metering.latest().currentBelowNoiseFloor;
    nf["biasDrift"] = metering.latest().ctBiasDrift;
  }
  {
    const Measurement lm = metering.latest();
    if (!isnan(lm.currentRawA)) i["rawA"] = roundf(lm.currentRawA * 1000) / 1000.0f;  // raw window RMS, preserved
    if (!isnan(lm.currentFiltA)) i["filteredA"] = roundf(lm.currentFiltA * 1000) / 1000.0f;  // 50 Hz + odd harmonics, ungated
    if (!isnan(lm.syncHz)) i["syncHz"] = roundf(lm.syncHz * 100) / 100.0f;
    i["calibrationRequired"] = lm.currentCalRequired;
  }
}
// Bench fault injection: `meter test vscale <x>` | `meter test force <v|i1> <mid|clip|flat>` |
// `meter test off`. Only in RELAY_HW_DISABLED builds; not persisted.
bool meterTest(const String& a, const String& b, const String& c) {
#if !RELAY_LIVE  // never in a build that can energize the coil (a scaled voltage could fake "grid present")
  if (a == "off") {
    for (const char* k : {"v", "i1", "i2"}) {
      if (!calChannel(k)) continue;
      calChannel(k)->setTestScale(1.0f);
      calChannel(k)->setTestForce(AdcChannel::Status::Ok, false);
    }
    gMeterTestActive = false;
    Serial.println("[meter] TEST injection cleared");
    return true;
  }
  if (a == "vscale") {
    voltageSensor.channel().setTestScale(b.toFloat());
    gMeterTestActive = true;
    Serial.printf("[meter] TEST voltage scale x%.3f (not persisted)\n", b.toFloat());
    return true;
  }
  if (a == "force") {
    AdcChannel* ch = calChannel(b);
    AdcChannel::Status s;
    if (c == "mid") s = AdcChannel::Status::MidpointOut;
    else if (c == "clip") s = AdcChannel::Status::Clipping;
    else if (c == "flat") s = AdcChannel::Status::Flat;
    else return false;
    if (!ch) return false;
    ch->setTestForce(s, true);
    gMeterTestActive = true;
    Serial.printf("[meter] TEST force %s status %s (not persisted)\n", b.c_str(), AdcChannel::wire(s));
    return true;
  }
#else
  (void)a; (void)b; (void)c;
#endif
  return false;
}
#else
static MeasurementEngine metering(voltageSensor, currentSensor);
bool meterTest(const String&, const String&, const String&) { return false; }
bool meterCurrentCalibrated() { return false; }
bool meterSetCal(const String&, float) { return false; }
void meterReport() { Serial.println("[meter] simulated measurement build (METER_BACKEND=METER_SIMULATED)"); }
static void loadSensorThresholds() {}
static void noisePump() {}
void meterRaw(const String&) { Serial.println("[raw] simulated measurement build: no pin samples"); }
bool rawSnapshotJson(const String&, String&) { return false; }
bool meterCalCommand(const String* t, int n) {
  if (n >= 2 && t[1] == "ct") {
    Serial.printf("[cal] CT model %s (simulated measurement build)\n", currentSensor.ctModel());
    return true;
  }
  meterReport();
  return true;
}
void sensorDetailTelemetry(JsonObject v, JsonObject i) {
  v["sensor"] = "SIMULATED";
  v["cal"] = "SIMULATED";
  v["noAcBelowV"] = metering.noAcBelowV();
  i["sensor"] = "SIMULATED";
  i["cal"] = "SIMULATED";
  i["model"] = currentSensor.ctModel();
  i["nominalAPerV"] = cfg::ctNominalAPerV(currentSensor.ctModel());
  i["noiseCutoffA"] = metering.currentCutoffA();
}
#endif
#if RFID_BACKEND == RFID_MFRC522
void requestRfidDiagnostics() { rfid.requestDiagnostics(); }
#endif

static WallboxController wallbox(metering, contactor, rfid, powerSupply, currentSensor);

// -- v1.8.0 OFF-only self-tests (serial console only, never REST / app / cloud) --
// Each one can only make the coil drop: it never requests ON and never feeds a
// value that could look like grid or a valid reading. Allowed in relay-live builds.
//   selftest sensorfault  forces the EV current channel FLAT (invalid windows) through the
//                         REAL validity -> debounce -> SENSOR_FAULT -> relay OFF path and
//                         prints the measured latency coil HIGH -> LOW (target <= 2000 ms).
//   selftest hang         stops loop(): the esp_timer coil guard must drop GPIO12 within
//                         kCoilHeartbeatMs (guardTrips +1), then the task watchdog resets.
//   selftest panic        abort(): firmware failure -> reset -> GPIO12 input, pulled LOW.
struct SelfTest { bool active = false; uint32_t t0 = 0; bool coilAtStart = false; };
static SelfTest gSelfTest;
static void selfTestClearForce() {
#if METER_BACKEND == METER_ADC
  currentSensor.channel().setTestForce(AdcChannel::Status::Ok, false);
#endif
}
bool selfTest(const String& what) {
#if METER_BACKEND == METER_ADC
  if (what == "sensorfault") {
    gSelfTest.active = true;
    gSelfTest.t0 = millis();
    gSelfTest.coilAtStart = relay.outputHigh();
    currentSensor.channel().setTestForce(AdcChannel::Status::Flat, true);  // NOT gMeterTestActive: the real fault path must trip
    Serial.printf("[selftest] sensorfault injected at %lu ms, coil %s\n", (unsigned long)gSelfTest.t0,
                  gSelfTest.coilAtStart ? "ON (timing)" : "OFF (latency not measurable - tap a card first)");
    return true;
  }
#endif
  if (what == "hang") {
    Serial.printf("[selftest] loop hang: coil guard must drop GPIO12 within %lu ms, then WDT reset (guardTrips now %lu)\n",
                  (unsigned long)cfg::kCoilHeartbeatMs, (unsigned long)relay.guardTrips());
    Serial.flush();
    const uint32_t t0 = millis();
    const uint32_t trips0 = relay.guardTrips();
    bool reported = false;
    for (;;) {  // no service(): the heartbeat stops, the guard timer acts; the loop WDT resets the chip
      if (!reported && relay.guardTrips() > trips0) {
        // v1.8.0: times taken inside the guard (when the pin went LOW), not when this loop notices it.
        Serial.printf("[selftest] guard dropped coil %lu ms after the last heartbeat (%lu ms after the hang began), "
                      "limit %lu ms, %s (guardTrips %lu)\n",
                      (unsigned long)relay.lastGuardAgeMs(), (unsigned long)(relay.lastGuardTripMs() - t0),
                      (unsigned long)(cfg::kCoilHeartbeatMs + cfg::kCoilGuardPeriodMs),
                      relay.lastGuardAgeMs() < 2000 ? "PASS < 2000 ms" : "FAIL >= 2000 ms", (unsigned long)relay.guardTrips());
        reported = true;
      }
      delay(1);
    }
  }
  if (what == "panic") {
    Serial.println("[selftest] abort() - firmware failure; GPIO12 returns to input (10k pull-down) on reset");
    Serial.flush();
    abort();
  }
  return false;
}
static void selfTestTick() {
  if (!gSelfTest.active) return;
  const uint32_t dt = millis() - gSelfTest.t0;
  const bool off = !relay.outputHigh();
  if (off && gSelfTest.coilAtStart) {
    selfTestClearForce();
    gSelfTest.active = false;
    Serial.printf("[selftest] sensorfault: coil OFF after %lu ms (%s, limit 2000 ms) block=%s faults=0x%04x guardTrips=%lu\n",
                  (unsigned long)dt, dt <= 2000 ? "PASS" : "FAIL", relay.blockReason(), (unsigned)wallbox.faults(),
                  (unsigned long)relay.guardTrips());
    Serial.println("[selftest] the session stays stopped; tap a card again after the fault clears");
  } else if (!gSelfTest.coilAtStart && dt > 3000) {
    selfTestClearForce();
    gSelfTest.active = false;
    Serial.printf("[selftest] sensorfault: injection cleared after %lu ms (coil was OFF, no timing) faults=0x%04x\n",
                  (unsigned long)dt, (unsigned)wallbox.faults());
  } else if (dt > 5000) {
    selfTestClearForce();
    gSelfTest.active = false;
    Serial.printf("[selftest] sensorfault: FAIL coil still %s after %lu ms\n", off ? "OFF" : "ON", (unsigned long)dt);
  }
}
static WifiManager wifi;
// Relay-live builds (DEMO_MODE / MAINS_COMMISSIONED): no simulation hooks at all
// (REST /api/*/simulate and serial sim commands answer UNSUPPORTED), so no
// simulated card, grid, fault or load can ever reach the coil driver.
static SimulationHooks* const hooks = RELAY_LIVE ? nullptr : &simHooks;
bool relayOutputHigh() { return relay.outputHigh(); }
const char* relayBlockReason() { return relay.blockReason(); }
uint32_t relayGuardTrips() { return relay.guardTrips(); }
static ApiServer api(wallbox, currentSensor, hooks);
static SerialConsole console(wallbox, wifi, api, hooks);
static DisplayUi display;  // read-only observer of the controller
static CloudLink cloud(wallbox);  // remote access via the cloud relay (outbound HTTPS)
void cloudProvision(const String& url, const String& key) { cloud.requestProvision(url, key); }
void cloudPair() { cloud.requestPairCode(); }
void cloudStatus() { cloud.printStatus(); }
void cloudClear() { cloud.clearConfig(); }
// Edge-AI anomaly detector (src/anomaly): own task on core 1, ADVISORY ONLY.
static AnomalyTask anomalyAi(metering);
static const char* shortClass(uint8_t c) {
  switch (c) {
    case anomaly::kCurrentFluctuation: return "current unstable";
    case anomaly::kVoltageSagUnderLoad: return "V sag under load";
    case anomaly::kOvercurrentCreep: return "current creeping up";
    case anomaly::kCurrentWhileOff: return "current while OFF";
    case anomaly::kImplausibleValues: return "implausible values";
    case anomaly::kDropoutStale: return "data missing/stale";
    case anomaly::kOverLimit: return "house over limit";
  }
  return "anomaly";
}
// Task stack high-water marks (Run 6): bytes of stack NEVER used since boot
// (uxTaskGetStackHighWaterMark; on ESP32 the unit is bytes). Sampled from loop()
// every 10 s (xTaskGetHandle walks the task list), reported in [stat] and status.
struct TaskStack { const char* name; uint32_t sizeBytes; int32_t freeMin; };
static TaskStack gStacks[] = {
    {"anomaly", 6144, -1}, {"metering", 6144, -1}, {"cloud", 12288, -1}, {"rfid", 4096, -1}, {"loopTask", 8192, -1},
};
static void sampleStacks() {
  for (auto& t : gStacks) {
    TaskHandle_t h = strcmp(t.name, "loopTask") == 0 ? xTaskGetCurrentTaskHandle() : xTaskGetHandle(t.name);
    t.freeMin = h ? (int32_t)uxTaskGetStackHighWaterMark(h) : -1;  // -1 = task not running in this build
  }
}
void stackTelemetry(JsonObject o) {
  o["unit"] = "bytes free (min since boot)";
  for (const auto& t : gStacks) {
    if (t.freeMin < 0) continue;
    JsonObject j = o[strcmp(t.name, "loopTask") == 0 ? "loop" : t.name].to<JsonObject>();
    j["free"] = t.freeMin;
    j["size"] = t.sizeBytes;
  }
}
void anomalyTelemetry(JsonObject o) {
  const anomaly::Snapshot s = anomalyAi.snapshot();
  o["model"] = anomaly::model::kVersion;
  o["label"] = anomaly::model::kLabel;  // MODEL: PUBLIC+SYNTHETIC DATA
  o["source"] = anomaly::sourceName(s.source);
  JsonArray labels = o["labels"].to<JsonArray>();
  labels.add(anomaly::model::kLabel);
  if (s.source == anomaly::Source::Sim) labels.add("SIMULATED");
  else if (!meterCurrentCalibrated()) labels.add("UNCALIBRATED");
  o["advisory"] = true;
  o["running"] = s.running;
  o["frames"] = s.frames;
  o["score"] = roundf(s.r.score * 1000) / 1000.0f;
  o["class"] = anomaly::className(s.r.cls);
  o["warn"] = s.p.warn;
  o["consecutive"] = s.p.consecutive;
  o["warnings"] = s.warnings;
  JsonArray fl = o["flags"].to<JsonArray>();
  for (uint16_t f : anomaly::kAllRuleFlags)
    if (s.r.flags & f) fl.add(anomaly::flagName(f));
  o["autoPause"] = anomalyAi.kSource == anomaly::Source::Real && ANOMALY_AUTO_PAUSE;
  o["pauseRequests"] = s.pauseRequests;
  if (s.source == anomaly::Source::Sim) o["simExpected"] = anomaly::className(s.simExpected);
  JsonObject f = o["features"].to<JsonObject>();
  f["v"] = roundf(s.r.f.v * 10) / 10.0f;
  f["iEv"] = roundf(s.r.f.iEv * 100) / 100.0f;
  f["iHouse"] = roundf(s.r.f.iHouse * 100) / 100.0f;
  f["pf"] = roundf(s.r.f.pf * 1000) / 1000.0f;
  f["stdI10"] = roundf(s.r.f.stdI10 * 1000) / 1000.0f;
  f["rangeI10"] = roundf(s.r.f.rangeI10 * 1000) / 1000.0f;
  f["slopeVi10"] = roundf(s.r.f.slopeVi10 * 1000) / 1000.0f;
  f["itrend60"] = roundf(s.r.f.itrend60 * 1000) / 1000.0f;
  f["contactor"] = s.r.f.contactor;
  if (s.stepUs) o["stepUs"] = s.stepUs;  // measured on the device only when this firmware actually runs
  if (gStacks[0].freeMin >= 0) o["stackFreeBytes"] = gStacks[0].freeMin;  // AnomalyTask high-water mark (6 KB stack)
}
void requestDisplayHealthReport() { display.requestHealthReport(); }
void requestDisplayGlitchTest() { display.requestGlitchTest(); }

static uint32_t lastPlantMs = 0;
static bool meterBootReport = false;  // print sensor status/calibration after the first windows
static uint32_t lastReportMs = 0;

void setup() {
  Serial.begin(115200);
  relay.begin();  // first: GPIO12 driven LOW (relay OFF) before anything else runs
  gRelayLowAtMs = millis();
  delay(200);
  Serial.println();
  Serial.println("==================================================");
  Serial.printf(" %s  (%s)  - %s\n", FW_PRODUCT, FW_BUILD,
                RELAY_LIVE && DEMO_MODE ? "NO-LOAD CONTACTOR TEST build (not an EV charger)" : "SmartCharge Wallbox");
  Serial.printf(" RESET reason %d; GPIO12 driven LOW at %lu ms after boot (before any other init)\n",
                (int)esp_reset_reason(), (unsigned long)gRelayLowAtMs);
  Serial.printf(" Chip %s rev %d, %d MHz, heap %u\n", ESP.getChipModel(), ESP.getChipRevision(), ESP.getCpuFreqMHz(),
                ESP.getFreeHeap());
  Serial.printf(" MEASUREMENT: %s\n", METER_BACKEND == METER_ADC
                    ? (VOLTAGE_SENSOR_INSTALLED
                           ? (HOUSE_CT_INSTALLED ? "REAL ADC1 (V=ZMPT101B GPIO35, I_ev=SCT-013-100 100A/1V GPIO34, I_house GPIO36)"
                                                 : "REAL ADC1 (V=ZMPT101B GPIO35, I_ev=SCT-013-100 100A/1V GPIO34; no house CT)")
                           : "REAL ADC1 I_ev=SCT-013-100 100A/1V GPIO34 ONLY (no voltage sensor: V/grid/power/energy UNAVAILABLE; no house CT)")
                    : "SIMULATED");
  Serial.printf(" RELAY (contactor coil only): %s   CONTACTOR FEEDBACK: %s\n",
                RELAY_HW_DISABLED ? "HW DISABLED (RELAY_HW_DISABLED=1, GPIO12 held LOW always)"
                : DEMO_MODE       ? "ENABLED GPIO12 (NO-LOAD TEST: 60 s auto-stop, 65 s hard limit)"
                                  : "ENABLED GPIO12 (MAINS_COMMISSIONED, checklist signed, 24 h session limit)",
                RELAY_LIVE ? "INFERRED from coil output (no auxiliary contact)" : "SIMULATED");
  if (DEMO_MODE) Serial.println(" *** NO-LOAD CONTACTOR TEST - outputs 2/4 EMPTY - NOT AN EV CHARGER; current UNCALIBRATED ***");
  Serial.printf(" RFID: %s\n", RFID_BACKEND == RFID_MFRC522 ? "REAL MFRC522 (SPI SS=5 SCK=18 MOSI=23 MISO=19 RST=22)"
                                                             : "SIMULATED");
  Serial.printf(" DISPLAY: %s\n", DISPLAY_TFT ? "TFT ILI9341 240x320, 8-bit parallel (RST=32 CS=33 RS=15 WR=4 RD=2 D0-D7=21,13,26,25,17,16,27,14)"
                                            : "none");
  {
    const esp_partition_t* app0 = esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_OTA_0, nullptr);
    const esp_partition_t* nvs = esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_NVS, nullptr);
    Serial.printf(" PARTITIONS: app0 %u KB%s, nvs @0x%x %u KB\n", app0 ? (unsigned)(app0->size / 1024) : 0,
                  app0 && app0->size == 0x1E0000 ? " (min_spiffs OK)" : " (WARNING: not min_spiffs)",
                  nvs ? (unsigned)nvs->address : 0, nvs ? (unsigned)(nvs->size / 1024) : 0);
  }
  Serial.println("==================================================");
  meterBootReport = true;

  // Boot splash first, so the screen is alive while RFID / Wi-Fi start.
  if (DISPLAY_TFT) Serial.printf("[ui] display %s\n", display.begin() ? "ready" : "INIT FAILED");

  stateMutex();
  plant.begin();
  loadSensorThresholds();  // no-AC / current cut-off from NVS (2026-11-17)
  metering.begin();
  anomalyAi.begin();  // advisory edge-AI task (core 1)
  wallbox.onEvent = [](const EventRecord& e) {
    JsonDocument d;
    protocol::eventFrame(d, e);
    String s;
    serializeJson(d, s);
    api.broadcast(s);
  };
  wallbox.onRfid = [](const char* result, const char* user, const char* uid) {
    JsonDocument d;
    protocol::rfidFrame(d, result, user, uid);
    String s;
    serializeJson(d, s);
    api.broadcast(s);
  };
  {
    StateLock lock;
    wallbox.begin();
  }

  wifi.begin();
  api.begin();
  cloud.begin();
  Serial.printf("[api] ready  http://%s/api/health   ws://%s/ws\n", wifi.ip().c_str(), wifi.ip().c_str());
  lastPlantMs = millis();
  // Task watchdog on loop(): a hang resets the ESP32; GPIO12 then returns to an
  // input held LOW by the 10k pull-down, so the relay drops OFF in hardware.
  enableLoopWDT();
  Serial.println("[wdt] loop watchdog enabled");
}

static uint32_t gLoopPrevMs = 0, gLoopMaxOnMs = 0;  // v1.8.0: longest loop() period while the coil is ON
void loop() {
  const uint32_t now = millis();
  if (gLoopPrevMs && relay.outputHigh() && now - gLoopPrevMs > gLoopMaxOnMs) gLoopMaxOnMs = now - gLoopPrevMs;
  gLoopPrevMs = now;

  // Simulated physics (vehicle load follows the contactor).
  plant.update(now - lastPlantMs, contactor.feedbackClosed());
  lastPlantMs = now;

  const bool appUp = api.appConnected();
  const bool cloudUp = cloud.online();
  {
    StateLock lock;
    wallbox.tick();
    // Comm-loss policy (Run 6): the session continues locally; remote commands
    // are refused while OFFLINE/RECONNECTED; buffered data is synced on reconnect.
    wallbox.updateLink(appUp, cloudUp, now);
    // Any blocking fault forces the relay OFF and refuses ON, independent of
    // connection state (the controller also opens the contactor on faults).
    const bool blocking = wallbox.faults() & ~kNonBlockingFaults;
    relay.setFault(blocking);
    // Coil interlock + heartbeat (core/CoilInterlock.h): the coil stays energized
    // only while the loop keeps calling this with fresh, valid, non-simulated data.
    // The profile's max ON time (DEMO 65 s, commissioned 24 h + 2 min) is enforced there,
    // independent of the controller's own auto-stop.
    // Grid: measured when a voltage sensor is fitted. Without one it cannot be
    // measured and is not a coil-interlock input (the coil is mains-fed and
    // simply does not pull in without mains).
    relay.service(blocking, wallbox.lastValidWindowMs() != 0, wallbox.lastValidWindowMs(),
                  !VOLTAGE_MEASURED || wallbox.gridAvailable(),
                  wallbox.simulationOverrideActive() || gMeterTestActive);
    selfTestTick();
    // v1.8.0: CT floor re-capture only while the coil is OFF and no session is open.
    {
      const ChargingState st = wallbox.state();
      metering.setIdleOff(!relay.outputHigh() && !relay.isOn() && st != ChargingState::Charging &&
                          st != ChargingState::Paused);
    }
    // Edge-AI hooks: inputs for the REAL data source; optional auto-pause request
    // (ANOMALY_AUTO_PAUSE=1 and REAL source only) goes through the state machine's
    // own PAUSE validation — never to the relay directly.
    anomalyAi.setInputs(wallbox.contactorCommanded(), wallbox.config().houseLimitA);
    if (anomalyAi.takePauseRequest()) {
      const Reject r = wallbox.pauseCharging();
      Serial.printf("[anomaly] auto-pause request -> %s\n", r == Reject::None ? "PAUSED by state machine" : wire(r));
    }
  }
  // Display: snapshot under the lock, draw outside it.
  {
    UiModel ui;
    {
      StateLock lock;
      ui.state = wallbox.state();
      ui.rfid = wallbox.rfidState();
      ui.grid = wallbox.gridAvailable();
      ui.readerFault = wallbox.faults() & F_RFID_READER;
      ui.relayOn = relay.isOn();
      ui.relayHwDisabled = RelayController::hwDisabled();
      const auto& m = wallbox.measurement();
      ui.voltageV = m.voltageValid ? m.voltageV : NAN;
      ui.noAc = m.voltageValid && !m.gridPresent;  // fw 1.7.1: TFT shows "No AC", never a scaled noise value
      ui.currentA = m.currentValid ? m.currentA : NAN;
      ui.calRequired = m.currentValid && m.currentCalRequired;
      ui.powerW = m.powerW;
      ui.demoMode = DEMO_MODE;
      ui.frequencyHz = m.frequencyHz;
      ui.energyKwh = wallbox.energyWh() / 1000.0f;
      ui.costEgp = ui.energyKwh * cfg::kDemoTariffEgpPerKwh;
      ui.demoLeftS = wallbox.demoSecondsLeft(millis());
      ui.currentCalibrated = meterCurrentCalibrated();
      for (uint16_t f : kAllFaults)
        if ((wallbox.faults() & ~kNonBlockingFaults) & f) {
          snprintf(ui.fault, sizeof(ui.fault), "Fault: %s", wire(static_cast<Fault>(f)));
          break;
        }
      const auto& lm = wallbox.loadManager();
      ui.houseA = lm.state() == LmState::Unavailable || lm.houseA() < 0 ? NAN : lm.houseA();
      strlcpy(ui.lmState, wallbox.lmDisabled() && lm.state() == LmState::Unavailable ? "DISABLED" : wire(lm.state()),
              sizeof(ui.lmState));
      strlcpy(ui.user, wallbox.authorizedUser(), sizeof(ui.user));
    }
    strlcpy(ui.pairCode, cloud.pairCode().c_str(), sizeof(ui.pairCode));
    {
      const anomaly::Snapshot a = anomalyAi.snapshot();
      if (a.p.warn) snprintf(ui.advisory, sizeof(ui.advisory), "AI%s: %s", a.source == anomaly::Source::Sim ? "(SIM)" : "", shortClass(a.r.cls));
    }
    {
      StateLock lock;
      const UndervoltagePolicy& uv = wallbox.undervoltage();
      const LinkState ls = wallbox.link().state();
      if (wallbox.pausedByUndervoltage() || uv.state() == UvState::Undervoltage)
        snprintf(ui.notice, sizeof(ui.notice), "LOW VOLTAGE <%.0fV - paused", uv.config().stopBelowV);
      else if (ls == LinkState::Offline)
        strlcpy(ui.notice, wallbox.activeSession() ? "OFFLINE - charging continues" : "OFFLINE - local only", sizeof(ui.notice));
      else if (ls == LinkState::Reconnected)
        strlcpy(ui.notice, "RECONNECTED - syncing", sizeof(ui.notice));
    }
    display.render(ui);
  }
  api.loop();
  wifi.loop();
  console.loop();

  noisePump();
  if (meterBootReport && metering.windows() >= 4) {
    meterBootReport = false;
    meterReport();
  }

  if (now - lastReportMs > 10000) {
    lastReportMs = now;
    sampleStacks();
    StateLock lock;
    const auto& m = wallbox.measurement();
    Serial.printf("[stat] loopMaxOnMs=%lu (heartbeat limit %lu)\n", (unsigned long)gLoopMaxOnMs, (unsigned long)cfg::kCoilHeartbeatMs);
#if METER_BACKEND == METER_ADC && CT_NOISE_FILTER
    {  // v1.8.0 CT noise line: broadband (raw) vs 50 Hz-filtered, mV at the pin and A (factor A/V)
      const float fac = currentSensor.channel().factor();
      const ctnf::FloorStats fs = metering.floorStats();
      Serial.printf("[ct] broadband %.2f mV = %.3f A | filtered %.3f mV = %.3f A @ %.2f Hz | shown %.2f A%s | floor mean %.3f sigma %.3f max %.3f A (%s #%lu) gate OFF %.2f ON %.2f A%s\n",
                    m.currentRawA / fac * 1000, m.currentRawA, m.currentFiltA / fac * 1000, m.currentFiltA, m.syncHz,
                    isnan(m.currentA) ? 0.0f : m.currentA, m.currentBelowNoiseFloor ? " (below floor)" : "",
                    fs.meanA, fs.sigmaA, fs.maxA, fs.valid ? (fs.fromBoot ? "boot" : "idle re-capture") : "collecting",
                    (unsigned long)fs.captures, metering.gateOffA(), metering.gateOnA(),
                    m.currentCalRequired ? " CALIBRATION REQUIRED" : "");
    }
#endif
    Serial.printf("[stat] coil out=%s block=%s guardTrips=%lu\n", relay.outputHigh() ? "ON" : "OFF", relay.blockReason(),
                  (unsigned long)relay.guardTrips());
    Serial.printf("[stat] ip=%s state=%s grid=%d backup=%d contactor=%s relay=%s gpio12=%d V=%.1f I=%.2f P=%.0f E=%.1fWh f=%.2f pf=%.3f Ihouse=%.2f faults=0x%02x ws=%lu heap=%u win=%lu drop=%lu inv=%lu\n",
                  wifi.ip().c_str(), wire(wallbox.state()), wallbox.gridAvailable(), wallbox.backupActive(),
                  wallbox.contactorClosed() ? (RELAY_LIVE ? "CLOSED(inferred)" : "CLOSED(sim)") : "OPEN", relay.isOn() ? "logicON" : "OFF",
                  digitalRead(cfg::kRelayPin), m.voltageV, m.currentA, m.powerW, wallbox.energyWh(), m.frequencyHz,
                  m.powerFactor, m.houseCurrentA, (unsigned)wallbox.faults(), (unsigned long)api.clients(),
                  ESP.getFreeHeap(), (unsigned long)metering.windows(), (unsigned long)metering.droppedWindows(),
                  (unsigned long)metering.invalidWindows());
    const anomaly::Snapshot a = anomalyAi.snapshot();
    Serial.printf("[anomaly] src=%s frames=%lu score=%.2f class=%s flags=0x%02x warn=%d warnings=%lu stepUs=%lu\n",
                  anomaly::sourceName(a.source), (unsigned long)a.frames, a.r.score, anomaly::className(a.r.cls), a.r.flags,
                  a.p.warn, (unsigned long)a.warnings, (unsigned long)a.stepUs);
    // Run 6: stack high-water marks (bytes never used), undervoltage + link state.
    Serial.printf("[stat] stackFree anomaly=%ld/%lu metering=%ld/%lu cloud=%ld/%lu rfid=%ld/%lu loop=%ld/%lu B\n",
                  (long)gStacks[0].freeMin, (unsigned long)gStacks[0].sizeBytes, (long)gStacks[1].freeMin,
                  (unsigned long)gStacks[1].sizeBytes, (long)gStacks[2].freeMin, (unsigned long)gStacks[2].sizeBytes,
                  (long)gStacks[3].freeMin, (unsigned long)gStacks[3].sizeBytes, (long)gStacks[4].freeMin,
                  (unsigned long)gStacks[4].sizeBytes);
    Serial.printf("[stat] uv=%s pausedByUV=%d link=%s remoteCmds=%s buffer=%d/%d\n", wallbox.undervoltage().phase(),
                  wallbox.pausedByUndervoltage(), wire(wallbox.link().state()),
                  wallbox.link().remoteCommandsAllowed() ? "ON" : "REJECTED", wallbox.offlineBuffer().count(),
                  OfflineBuffer::kCapacity);
  }
  delay(5);
}
