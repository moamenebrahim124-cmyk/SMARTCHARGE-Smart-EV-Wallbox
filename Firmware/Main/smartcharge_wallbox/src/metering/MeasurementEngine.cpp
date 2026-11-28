#include "MeasurementEngine.h"

#include "../config.h"
#include "../util/QuietBus.h"

// Single quiet-bus gate (util/QuietBus.h): RFID / TFT stay off the bus while a window is sampled.
QuietBus& quietBus() {
  static FreeRtosQuietMutex m;
  static QuietBus b(m);
  return b;
}

static float gV[cfg::kWindowSamples];
static float gI[cfg::kWindowSamples];
static float gH[cfg::kWindowSamples];
static uint32_t gT[cfg::kWindowSamples];
static float gTmp[cfg::kWindowSamples];
static MeasurementEngine::RawSnapshot gSnap;  // last published window (diagnostics)

static inline float med3(float a, float b, float c) { return max(min(a, b), min(max(a, b), c)); }

// 5-point median (edges clamped), in place via gTmp. Removes the 1-3 sample
// ADC spikes seen on the bench; distorts a clean 50 Hz sine at 4 kHz by < 0.05 %.
static void despike(float* x, uint32_t n) {
  for (uint32_t k = 0; k < n; k++) {
    float v[5];
    for (int j = 0; j < 5; j++) {
      int idx = (int)k + j - 2;
      idx = idx < 0 ? 0 : (idx >= (int)n ? (int)n - 1 : idx);
      v[j] = x[idx];
    }
    for (int i = 1; i < 5; i++)
      for (int j = i; j > 0 && v[j - 1] > v[j]; j--) { const float t = v[j]; v[j] = v[j - 1]; v[j - 1] = t; }
    gTmp[k] = v[2];
  }
  memcpy(x, gTmp, n * sizeof(float));
}

void MeasurementEngine::CtFilter::apply(float& irms, float& watts, float cutoffA) {
  i[2] = i[1]; i[1] = i[0]; i[0] = irms;
  p[2] = p[1]; p[1] = p[0]; p[0] = watts;
  if (n < 3) n++;
  const float mi = n < 3 ? irms : med3(i[0], i[1], i[2]);
  const float mp = n < 3 ? watts : med3(p[0], p[1], p[2]);
  above = mi > cutoffA ? above + 1 : 0;
  if (above >= cfg::kCtPersistWindows) {
    irms = mi;
    watts = mp;
  } else {
    irms = 0;
    watts = 0;
  }
}

chv::Limits MeasurementEngine::limits() {
  chv::Limits l;
  l.clipLowMv = cfg::kAdcClipLowMv;
  l.clipHighMv = cfg::kAdcClipHighMv;
  l.midLowMv = cfg::kAdcMidLowMv;
  l.midHighMv = cfg::kAdcMidHighMv;
  l.gridPresentV = cfg::kGridPresentVrms;
  l.fMinHz = cfg::kFreqMinHz;
  l.fMaxHz = cfg::kFreqMaxHz;
  return l;
}

void MeasurementEngine::begin() {
  vs_.begin();
  cs_.begin();
  if (hs_) hs_->begin();
  snapLock_ = xSemaphoreCreateMutex();
  // Core 0 at low priority: Wi-Fi/TCP tasks (higher priority) preempt it, and
  // the 40 ms pause per window lets the idle task feed the watchdog. Sample
  // timestamps are real, so preemption only adds jitter, not frequency error.
  xTaskCreatePinnedToCore(taskEntry, "metering", 6144, this, 1, nullptr, 0);
}

Measurement MeasurementEngine::latest() {
  portENTER_CRITICAL(&mux_);
  Measurement m = latest_;
  portEXIT_CRITICAL(&mux_);
  return m;
}

bool MeasurementEngine::copyRawSnapshot(RawSnapshot& out, uint32_t waitMs) {
  if (!snapLock_ || xSemaphoreTake(snapLock_, pdMS_TO_TICKS(waitMs)) != pdTRUE) return false;
  const bool ok = gSnap.n > 0;
  if (ok) out = gSnap;
  xSemaphoreGive(snapLock_);
  return ok;
}

void MeasurementEngine::taskEntry(void* self) { static_cast<MeasurementEngine*>(self)->run(); }

void MeasurementEngine::run() {
  const bool real = !vs_.simulated();
  for (;;) {
    vs_.beginWindow();
    cs_.beginWindow();
    if (hs_) hs_->beginWindow();
    quietBus().beginSampling();  // waits <= 100 ms for RFID/TFT to finish; never blocks longer
    const uint32_t t0 = micros();
    uint32_t next = t0;
    for (uint32_t k = 0; k < cfg::kWindowSamples; k++) {
      while ((int32_t)(micros() - next) < 0) { /* pace to 4 kHz */ }
      const uint32_t t = micros();
      gV[k] = vs_.readInstantVolts();
      gI[k] = cs_.readInstantAmps();
      if (hs_) gH[k] = hs_->readInstantAmps();
      gT[k] = t - t0;
      next += cfg::kSampleIntervalUs;
    }
    quietBus().endSampling();
    vs_.endWindow();
    cs_.endWindow();
    if (hs_) hs_->endWindow();
    // Reject windows whose sampling was interrupted (task preempted, e.g. by
    // Wi-Fi start-up): a gap breaks the uniform-sampling assumption and gives
    // wrong RMS/frequency. Never publish such a window.
    uint32_t maxGap = 0;
    for (uint32_t k = 1; k < cfg::kWindowSamples; k++) maxGap = max(maxGap, gT[k] - gT[k - 1]);
    if (maxGap > cfg::kMaxSampleGapUs) {
      dropped_++;
      vTaskDelay(pdMS_TO_TICKS(10));
      continue;
    }
    // Diagnostics snapshot of the raw window (skipped if a reader holds it).
    const bool snap = snapLock_ && xSemaphoreTake(snapLock_, 0) == pdTRUE;
    if (snap) {
      memcpy(gSnap.i, gI, sizeof(gI));
      memcpy(gSnap.v, gV, sizeof(gV));
      memcpy(gSnap.tUs, gT, sizeof(gT));
      gSnap.n = cfg::kWindowSamples;
      gSnap.window = windows_.load();
    }
    if (real) {
      despike(gV, cfg::kWindowSamples);
      despike(gI, cfg::kWindowSamples);
      if (hs_) despike(gH, cfg::kWindowSamples);
    }
    // CT_NOISE_FILTER: RMS / power over the largest whole number of mains periods.
    const int nCalc = (CT_NOISE_FILTER && real) ? ctnf::wholeCycleCount(gT, cfg::kWindowSamples, lastFreqHz_)
                                                : (int)cfg::kWindowSamples;
    const auto r = PowerCalculator::compute(gV, gI, gT, nCalc);
    if (r.freqHz >= 45.0f && r.freqHz <= 55.0f) lastFreqHz_ = r.freqHz;

    // Per-channel validity (metering/ChannelValidity.h). A fault in one
    // channel never hides the other; nothing invalid is turned into a value.
    const chv::Limits L = limits();
    PinStats vp, ip;
    const bool hasVp = vs_.pinStats(vp), hasIp = cs_.pinStats(ip);
    const float vMean = hasVp ? vp.meanMv : (L.midLowMv + L.midHighMv) / 2;
    const float iMean = hasIp ? ip.meanMv : (L.midLowMv + L.midHighMv) / 2;
    // No voltage sensor fitted (VOLTAGE_MEASURED=0): the channel is NOT_INSTALLED —
    // never NO_AC (that would claim a measured "no supply"), never a fault.
    // Mains presence (fw 1.7.1): >= 150 V AND >= 7 valid 50 Hz zero crossings AND a
    // sine-like crest factor. Otherwise NO_AC (0 V): noise x calibration factor is
    // never reported as a voltage (bench 2026-11-28: 82-123 V of adapter noise, no mains).
    chv::MainsReason mainsWhy = chv::MainsReason::BelowThreshold;
    chv::State vSt = VOLTAGE_MEASURED ? chv::classifyVoltageMains(vs_.rawStatus(), vMean, r.vrms, r.vpeak, r.freqHz,
                                                                  r.zeroCrossings, noAcV_, L, &mainsWhy, r.rawZeroCrossings)
                                      : chv::State::NotInstalled;
    chv::State iSt = chv::classifyCurrentRaw(cs_.rawStatus(), iMean, L);

    Measurement m;
    m.atMs = millis();
    m.voltageValid = chv::valid(vSt);
    if (vSt == chv::State::Ok) {
      m.gridPresent = r.vrms >= cfg::kGridPresentVrms;
      m.voltageV = r.vrms;
      m.frequencyHz = m.gridPresent ? r.freqHz : NAN;
    } else if (vSt == chv::State::NoAc) {
      m.gridPresent = false;
      m.voltageV = 0.0f;  // NO_AC: not mains -> 0 V, never the scaled noise value
      m.frequencyHz = NAN;
      m.vNoiseEquivalentV = r.vrms;  // diagnostic only (pin noise x factor), never shown as a voltage
    }
    m.mainsReason = static_cast<uint8_t>(mainsWhy);
    float watts = r.activeW;
    m.currentRawA = chv::valid(iSt) ? r.irms : NAN;  // raw broadband window RMS: diagnostics + fault/overcurrent path
    if (chv::valid(iSt)) {
      float irms = r.irms;
#if CT_NOISE_FILTER
      if (real) {
        // Boot auto-zero of the CT bias (coil OFF: >= 30 s minimum OFF time after any reset).
        zero_.add(iMean, r.irms);
        m.ctBiasDrift = zero_.biasDrift(iMean);
        // v1.8.0: 50 Hz + 3rd/5th/7th harmonic current over whole cycles, synchronized to the
        // ZMPT mains frequency (50 Hz fallback without mains) — metering/HarmonicRms.h.
        const bool mainsOk = vSt == chv::State::Ok && r.vrms >= cfg::kGridPresentVrms;
        const float fSync = hrms::syncFrequency(mainsOk, r.freqHz);
        const int nH = ctnf::wholeCycleCount(gT, cfg::kWindowSamples, fSync);
        const hrms::Result hr = hrms::compute(gI, gT, nH, fSync);
        const float filt = isnan(hr.rms) ? irms : hr.rms;
        m.currentFiltA = filt;
        m.syncHz = fSync;
        // Adaptive floor (boot + idle re-capture) and the capped hysteresis gate on the FILTERED value.
        floor_.window(filt, idleOff_.load(), millis());
        const ctnf::FloorStats fs = floor_.stats();
        portENTER_CRITICAL(&mux_);
        floorPub_ = fs;
        portEXIT_CRITICAL(&mux_);
        gate_.setCap(ctnf::kGateMaxA);
        gate_.configure(floor_.floorA(gateK_), gateHyst_);
        const ctnf::Corrected c = gate_.apply(filt, fs.valid ? fs.noiseA : 0.0f);
        irms = c.a;
        m.currentCalRequired = floor_.calibrationRequired(gateK_);
        carFilter_.apply(irms, watts, gate_.offA());
        if (!(irms > 0.0f)) watts = 0.0f;
      } else if (irms < 0.08f) {
        irms = 0.0f;
      }
#else
      if (real) carFilter_.apply(irms, watts, iCutoffA_);
      else if (irms < 0.08f) irms = 0.0f;  // simulated CT noise floor
#endif
      m.currentA = irms;
      iSt = chv::finishCurrent(iSt, irms);
#if CT_NOISE_FILTER
      if (real && iSt == chv::State::NoLoad) {
        iSt = chv::State::BelowNoiseFloor;  // 0 A used internally, never shown as measured
        m.currentBelowNoiseFloor = true;
      }
#endif
    } else {
      carFilter_.reset();
    }
    m.currentValid = chv::valid(iSt);
    m.voltageInstalled = VOLTAGE_MEASURED;
    m.supervisionValid = m.currentValid && (m.voltageValid || !VOLTAGE_MEASURED);
    m.voltageState = static_cast<uint8_t>(vSt);
    m.currentState = static_cast<uint8_t>(iSt);

    // Power / PF / energy only when BOTH inputs are valid; otherwise NAN (null).
    const chv::Derived d = chv::derive(vSt, iSt);
    m.windowValid = d.powerValid;
    if (d.powerValid) {
      const bool load = m.currentA > 0.0f && m.gridPresent;
      m.powerW = chv::windowPowerW(vSt, iSt, m.currentA, watts);  // 0 W without mains (fw 1.7.1)
      m.powerFactor = load && r.apparentVA > 1.0f ? r.pf : NAN;
    }
    if (d.anyInvalid) {
      int n = 0;
      if (!m.voltageValid && VOLTAGE_MEASURED) n += snprintf(m.invalidReason + n, sizeof(m.invalidReason) - n, "V %s", chv::wire(vSt));
      if (!m.currentValid && n < (int)sizeof(m.invalidReason))
        snprintf(m.invalidReason + n, sizeof(m.invalidReason) - n, "%sI_car %s", n ? "; " : "", chv::wire(iSt));
    }

    if (real) {
      // Debounced per channel: kSensorFaultWindows invalid windows raise the
      // channel fault, as many valid windows clear it (F6: now reachable).
      vDeb_.update(m.voltageValid || !VOLTAGE_MEASURED, cfg::kSensorFaultWindows);
      iDeb_.update(m.currentValid, cfg::kSensorFaultWindows);
      m.voltageFault = vDeb_.fault;
      m.currentFault = iDeb_.fault;
      m.sensorFault = m.voltageFault || m.currentFault;
      if (!m.supervisionValid) {
        invalidWindows_++;
        houseFilter_.reset();
      }
    } else {
      m.voltageFault = !m.voltageValid;  // simulated sensor failure: immediate (unchanged)
      m.currentFault = !m.currentValid;
    }
    if (hs_ && (m.voltageValid || !VOLTAGE_MEASURED)) {  // house current needs no voltage; house power does
      m.houseCurrentValid = hs_->healthy();
      if (m.houseCurrentValid) {
        const auto rh = PowerCalculator::compute(gV, gH, gT, cfg::kWindowSamples);
        float ih = rh.irms, ph = rh.activeW;
        houseFilter_.apply(ih, ph, iCutoffA_);
        m.houseCurrentA = ih;
        if (m.voltageValid && m.gridPresent) m.housePowerW = ph;
      } else {
        houseFilter_.reset();
      }
    }

    if (snap) {
      gSnap.irmsCalcA = r.irms;
      gSnap.vrmsCalc = r.vrms;
      gSnap.currentA = m.currentValid ? m.currentA : NAN;
      xSemaphoreGive(snapLock_);
    }
    portENTER_CRITICAL(&mux_);
    latest_ = m;
    portEXIT_CRITICAL(&mux_);
    windows_++;
    vTaskDelay(pdMS_TO_TICKS(40));  // let lower-priority tasks run
  }
}
