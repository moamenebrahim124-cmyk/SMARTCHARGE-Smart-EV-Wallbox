#include "SimulatedHardware.h"

#include <esp_random.h>
#include <math.h>

float simNoise(float amplitude) {
  // Sum of 3 uniforms ≈ gaussian-ish, zero mean, range ±amplitude.
  float s = 0;
  for (int i = 0; i < 3; i++) s += (esp_random() / 4294967295.0f) - 0.5f;
  return s * (2.0f / 1.5f) * amplitude;
}

void SimulatedPlant::begin() {
  gridOn_ = true;
  currentA_ = 0;
}

void SimulatedPlant::update(uint32_t dtMs, bool currentFlowPath) {
  const float dt = dtMs / 1000.0f;
  // Slow source-voltage drift (Ornstein–Uhlenbeck) around 231 V.
  float v = sourceVrms_;
  v += 0.03f * (231.0f - v) * dt + simNoise(0.35f) * sqrtf(dt);
  sourceVrms_ = constrain(v, 226.0f, 236.0f);
  // Mains frequency drift around 50 Hz.
  float f = freq_;
  f += 0.25f * (50.0f - f) * dt + simNoise(0.015f) * sqrtf(dt);
  freq_ = constrain(f, 49.85f, 50.15f);

  // Vehicle onboard charger: first-order soft-start (0 → 5 → 10 → 16 A).
  const bool flowing = gridOn_ && currentFlowPath;
  if (!flowing) {
    currentA_ = 0;  // contactor open or no grid: current stops at once
  } else {
    const float tau = 2.5f;
    const float alpha = 1.0f - expf(-dt / tau);
    currentA_ = currentA_ + (demandA_ - currentA_) * alpha;
  }
}

SimulatedPlant::Window SimulatedPlant::snapshot() {
  Window w;
  w.grid = gridOn_;
  const float i = currentA_ + (currentA_ > 0.2f ? simNoise(0.06f) : 0.0f);
  const float vTerm = sourceVrms_ - i * kSupplyOhm;  // sag under load
  // Onboard-charger PFC: better at high load. Kept within 0.90 … 0.99.
  const float pf = constrain(0.99f - 0.20f * expf(-i / 2.5f), 0.90f, 0.99f);
  w.vPeak = gridOn_ ? vTerm * 1.41421356f : 0.0f;
  w.iPeak = gridOn_ ? i * 1.41421356f : 0.0f;
  w.omega = 2.0f * PI * freq_;
  w.phi = acosf(pf);
  w.theta0 = (esp_random() / 4294967295.0f) * 2.0f * PI;
  w.t0us = micros();
  return w;
}

float SimulatedVoltageSensor::readInstantVolts() {
  if (fault_) return 0.0f;  // e.g. open circuit / no signal
  const SimulatedPlant::Window& w = plant_.window();
  const float t = (micros() - w.t0us) * 1e-6f;
  const float a = w.omega * t + w.theta0;
  // Fundamental + 1.2 % 3rd harmonic + noise, as a conditioned sensor would show.
  return w.vPeak * sinf(a) + 0.012f * w.vPeak * sinf(3 * a) + simNoise(0.4f);
}

float SimulatedCurrentSensor::readInstantAmps() {
  if (fault_) return 0.0f;
  const SimulatedPlant::Window& w = plant_.window();
  const float t = (micros() - w.t0us) * 1e-6f;
  const float a = w.omega * t + w.theta0 - w.phi;  // current lags voltage
  return w.iPeak * sinf(a) + simNoise(0.015f);
}

bool SimulatedRfid::poll(RfidScan& out) {
  if (!pending_) return false;
  pending_ = false;
  strlcpy(out.uid, uid_, sizeof(out.uid));
  return true;
}

void SimulatedRfid::present(bool authorizedCard) {
  strlcpy(uid_, authorizedCard ? kAuthorizedUid : kUnknownUid, sizeof(uid_));
  pending_ = true;
}
