#include "AnomalyFeatures.h"

#include <math.h>

namespace anomaly {

// Per 1 s frame:   v, iEv, iHouse, p, s, pf = p/s (s > 1 VA, else 0), contactor.
// Last 10 frames (valid ones only, need >= 5):
//   stdI10, rangeI10 (max - min), vstd10            population statistics
//   slopeVi10 = cov(v, i) / var(i) when var(i) >= 1 A^2, else 0          [V/A]
//   rstdI10   = std of i after removing its least-squares linear trend   [A]
// Last 60 frames (valid and i > 2 A, need >= 30):
//   itrend60  = least-squares slope of i over time                        [A/min]
// "valid" = frame valid and v, i finite. Accumulation in double.

void FeatureExtractor::reset() {
  head_ = count_ = 0;
  out_ = Features{};
}

const Features& FeatureExtractor::push(const Frame& f) {
  const bool ok = f.valid && isfinite(f.v) && isfinite(f.iEv);
  ring_[head_] = Slot{f.v, f.iEv, (uint8_t)(ok ? 1 : 0)};
  head_ = (head_ + 1) % kW60;
  if (count_ < kW60) count_++;

  Features o;
  o.v = f.v;
  o.iEv = f.iEv;
  o.iHouse = f.iHouse;
  o.p = f.p;
  o.s = f.s;
  o.contactor = f.contactor;
  o.pf = (ok && isfinite(f.s) && f.s > 1.0f) ? f.p / f.s : 0.0f;

  // 10-frame window; t = position 0..9 (oldest .. newest).
  const int n10 = count_ < kW10 ? count_ : kW10;
  double n = 0, si = 0, qi = 0, sv = 0, qv = 0, svi = 0, st = 0, qt = 0, sti = 0;
  float hi = -INFINITY, lo = INFINITY;
  for (int k = 0; k < n10; k++) {
    const Slot& s = ring_[(head_ - n10 + k + kW60) % kW60];
    if (!s.ok) continue;
    const double v = s.v, i = s.i, t = k;
    n += 1; si += i; qi += i * i; sv += v; qv += v * v; svi += v * i;
    st += t; qt += t * t; sti += t * i;
    if (s.i > hi) hi = s.i;
    if (s.i < lo) lo = s.i;
  }
  o.ready10 = n >= kMin10;
  if (o.ready10) {
    const double mi = si / n, mv = sv / n, mt = st / n;
    double varI = qi / n - mi * mi;
    double varV = qv / n - mv * mv;
    if (varI < 0) varI = 0;
    if (varV < 0) varV = 0;
    const double cov = svi / n - mi * mv;
    double varT = qt / n - mt * mt;
    if (varT < 0) varT = 0;
    const double covTi = sti / n - mt * mi;
    double resid = varI - (varT > 1e-9 ? covTi * covTi / varT : 0.0);
    if (resid < 0) resid = 0;
    o.stdI10 = (float)sqrt(varI);
    o.rangeI10 = hi - lo;
    o.vstd10 = (float)sqrt(varV);
    o.slopeVi10 = varI >= kSlopeMinVar ? (float)(cov / varI) : 0.0f;
    o.rstdI10 = (float)sqrt(resid);
  }

  // 60-frame trend over loaded frames; t = position 0..59.
  double m = 0, sT = 0, qT = 0, sY = 0, sTY = 0;
  for (int k = 0; k < count_; k++) {
    const Slot& s = ring_[(head_ - count_ + k + kW60) % kW60];
    if (!s.ok || !(s.i > kLoadA)) continue;
    const double t = k + (kW60 - count_), y = s.i;  // same positions as a full window
    m += 1; sT += t; qT += t * t; sY += y; sTY += t * y;
  }
  o.ready60 = m >= kMin60;
  if (o.ready60) {
    const double den = qT / m - (sT / m) * (sT / m);
    const double num = sTY / m - (sT / m) * (sY / m);
    o.itrend60 = den > 1e-9 ? (float)(num / den * 60.0) : 0.0f;
  }
  o.underLoad = ok && f.contactor && f.iEv > kLoadA && o.ready10;
  out_ = o;
  return out_;
}

}  // namespace anomaly
