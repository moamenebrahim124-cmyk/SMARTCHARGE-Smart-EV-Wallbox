#include "AnomalyTask.h"

#include <math.h>
#include <string.h>

namespace anomaly {

void RealDataSource::poll() {
  const Measurement m = meter_.latest();
  if (m.atMs == lastAtMs_) return;  // no new window (a stalled meter shows up as missing frames)
  lastAtMs_ = m.atMs;
  if (!m.windowValid) {
    nInvalid_++;
    if (strstr(m.invalidReason, "CLIP")) saturated_ = true;
    return;
  }
  if (!m.voltageValid || !m.currentValid) {
    nInvalid_++;
    return;
  }
  const double v = m.voltageV, i = m.currentA, h = m.houseCurrentValid ? m.houseCurrentA : NAN;
  nValid_++;
  sv2_ += v * v;
  si2_ += i * i;
  sh2_ += h * h;
  sp_ += isnan(m.powerW) ? 0.0 : m.powerW;
  ss_ += v * i;
}

// 1 s frame = RMS of the window RMS values, mean P, mean V*I (same as the dataset definition).
bool RealDataSource::next(Frame& out) {
  out = Frame{};
  out.contactor = contactor_.load();
  out.saturated = saturated_;
  if (nValid_ > 0) {
    out.valid = 1;
    out.v = sqrt(sv2_ / nValid_);
    out.iEv = sqrt(si2_ / nValid_);
    out.iHouse = sqrt(sh2_ / nValid_);  // NaN when the house CT is not available
    out.p = sp_ / nValid_;
    out.s = ss_ / nValid_;
  } else if (saturated_) {
    out.valid = 1;  // a clipping channel is reported as implausible, not as a dropout
    out.v = out.iEv = out.iHouse = out.p = out.s = NAN;
  }
  nValid_ = nInvalid_ = 0;
  saturated_ = false;
  sv2_ = si2_ = sh2_ = sp_ = ss_ = 0;
  return out.valid;
}

}  // namespace anomaly

using namespace anomaly;

void AnomalyTask::begin() {
  snap_.source = kSource;
  // Core 1, priority 1, 6 KB stack; wakes every 100 ms, detector step once per second.
  xTaskCreatePinnedToCore(entry, "anomaly", 6144, this, 1, nullptr, 1);
  Serial.printf("[anomaly] edge-AI detector %s (%s) source=%s auto-pause=%s — ADVISORY ONLY\n", model::kVersion,
                model::kLabel, sourceName(kSource), policy_.config().autoPause ? "ON" : "OFF");
}

void AnomalyTask::setInputs(bool contactorCommanded, float houseLimitA) {
  real_.setContactor(contactorCommanded);
  houseLimitA_ = houseLimitA;
}

Snapshot AnomalyTask::snapshot() {
  portENTER_CRITICAL(&mux_);
  Snapshot s = snap_;
  portEXIT_CRITICAL(&mux_);
  return s;
}

void AnomalyTask::run() {
  TickType_t wake = xTaskGetTickCount();
  uint32_t lastStepMs = millis();
  Snapshot local;
  local.source = kSource;
  for (;;) {
    vTaskDelayUntil(&wake, pdMS_TO_TICKS(100));
    if (kSource == Source::Real) real_.poll();
    const uint32_t now = millis();
    if (now - lastStepMs < 1000) continue;
    lastStepMs += 1000;
    if (now - lastStepMs > 5000) lastStepMs = now;  // never try to catch up after a long stall

    Frame f;
    bool reset = false;
    if (kSource == Source::Real) {
      real_.next(f);  // invalid frame = missing data (DROPOUT_STALE rule)
    } else {
      sim_.next(f);
      reset = sim_.clipStart();
      local.simExpected = sim_.expectedLabel();
    }
    if (reset) {
      det_.reset();
      policy_.reset();
    }
    det_.rules().setHouseLimit(houseLimitA_.load());
    det_.rules().setHouseRules(kSource == Source::Sim);  // REAL: EV-only (no house CT, Run 4)
    const uint32_t t0 = micros();
    const Result& r = det_.push(f);
    const PolicyOutput p = policy_.step(r.anomalous, kSource);
    local.stepUs = micros() - t0;
    local.r = r;
    local.p = p;
    local.frames++;
    local.running = true;
    if (p.newWarning) {
      local.warnings++;
      Serial.printf("[anomaly] WARNING (advisory) class=%s score=%.2f flags=0x%02x source=%s\n", className(r.cls), r.score,
                    r.flags, sourceName(kSource));
    }
    if (p.pauseRequest) {
      local.pauseRequests++;
      pendingPause_ = true;  // executed by loop() through WallboxController::pauseCharging()
    }
    if (p.pauseSuppressedSim) {
      local.pausesSuppressedSim++;
      Serial.println("[anomaly] auto-pause NOT requested: SIM data source never acts on the state machine");
    }
    portENTER_CRITICAL(&mux_);
    snap_ = local;
    portEXIT_CRITICAL(&mux_);
  }
}
