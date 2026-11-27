#include "PowerCalculator.h"

#include <math.h>

// Time-weighted statistics: each sample represents the time slice around it
// (half the interval to each neighbour). With uniform sampling this equals the
// plain mean; when the sampling task is briefly preempted (Wi-Fi), the samples
// around the gap are weighted accordingly instead of biasing RMS/power.
PowerCalculator::Result PowerCalculator::compute(const float* v, const float* i, const uint32_t* tUs, int n) {
  Result r;
  if (n < 16) return r;

  auto weight = [&](int k) -> double {
    const double left = k > 0 ? (double)(tUs[k] - tUs[k - 1]) : (double)(tUs[1] - tUs[0]);
    const double right = k < n - 1 ? (double)(tUs[k + 1] - tUs[k]) : (double)(tUs[n - 1] - tUs[n - 2]);
    return 0.5 * (left + right);
  };

  // 1) Remove DC offset (ADC mid-rail bias on real hardware).
  double sw = 0, mv = 0, mi = 0;
  for (int k = 0; k < n; k++) {
    const double w = weight(k);
    sw += w; mv += w * v[k]; mi += w * i[k];
  }
  if (sw <= 0) return r;
  mv /= sw; mi /= sw;

  // 2) RMS and active power P = mean(v·i) — includes the phase relation.
  double sv2 = 0, si2 = 0, svi = 0;
  for (int k = 0; k < n; k++) {
    const double w = weight(k);
    const double vv = v[k] - mv, ii = i[k] - mi;
    if (fabs(vv) > r.vpeak) r.vpeak = (float)fabs(vv);
    sv2 += w * vv * vv; si2 += w * ii * ii; svi += w * vv * ii;
  }
  r.vrms = sqrt(sv2 / sw);
  r.irms = sqrt(si2 / sw);
  r.activeW = svi / sw;
  r.apparentVA = r.vrms * r.irms;
  r.pf = r.apparentVA > 1.0f ? fminf(1.0f, fabsf(r.activeW) / r.apparentVA) : NAN;

  // 3) Frequency from rising zero crossings (hysteresis + linear interpolation
  //    on the real sample timestamps). Hysteresis 30 % of the peak; crossings
  //    closer than 12 ms (> 83 Hz) are noise on a real ADC and are ignored.
  const float hyst = fmaxf(5.0f, r.vrms * 1.414f * 0.3f);
  constexpr double kMinPeriodUs = 12000;
  bool armed = false;
  double firstT = -1, lastT = -1;
  int crossings = 0, crossingsRaw = 0;
  for (int k = 1; k < n; k++) {
    const float a = v[k - 1] - mv, b = v[k] - mv;
    if (a < -hyst) armed = true;
    if (armed && a < 0 && b >= 0) {
      crossingsRaw++;
      const double frac = a / (a - b);
      const double t = tUs[k - 1] + frac * (double)(tUs[k] - tUs[k - 1]);
      if (lastT >= 0 && t - lastT < kMinPeriodUs) { armed = false; continue; }
      if (firstT < 0) firstT = t;
      lastT = t;
      crossings++;
      armed = false;
    }
  }
  r.zeroCrossings = crossings;
  r.rawZeroCrossings = crossingsRaw;
  if (crossings >= 3 && lastT > firstT) r.freqHz = (crossings - 1) / ((lastT - firstT) * 1e-6);
  return r;
}
