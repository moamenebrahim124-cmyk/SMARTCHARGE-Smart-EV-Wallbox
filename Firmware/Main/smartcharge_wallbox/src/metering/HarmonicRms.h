#pragma once
// 50 Hz harmonic current (v1.8.0) — pure C++, host-tested in test/test_harmonic_rms.
//
// Problem: the idle CT pin noise is broadband (2026-11-28 captures: 0.5 % of the
// power in 45–55 Hz, the rest spread up to the 2 kHz Nyquist limit, aliased).
// A broadband RMS turns all of it into "amps".
//
// Method: single-bin DFTs (Goertzel-equivalent phasor rotation) at h·f for the
// odd harmonics h = 1, 3, 5, 7, over the largest WHOLE number of mains cycles in
// the window (ctnf::wholeCycleCount), with f taken from the ZMPT channel when
// mains is present (47–53 Hz) and 50 Hz otherwise. Over whole cycles these bins
// are orthogonal to DC and to each other, so
//     I_h  = |X_h| · 2/N / √2          (RMS of harmonic h)
//     I_filt = sqrt(I_1² + I_3² + I_5² + I_7²)
//
// Trade-off (documented): the equivalent noise bandwidth of each bin is ~1/T
// (5 Hz for a 200 ms window), 4 bins ≈ 20 Hz of the 2 kHz band, so white noise
// drops by ≈ sqrt(20/2000) = 0.1 in amplitude. What is NOT measured: even
// harmonics, harmonics above the 7th, inter-harmonics and DC. A real EV/
// resistive load is dominated by the fundamental and odd harmonics, so the error
// is small, but the filtered value is not a true-RMS reading of an arbitrary
// waveform. Faults, saturation and overcurrent therefore stay on the raw path
// (broadband RMS / pin statistics), never on this value.

#include <math.h>
#include <stdint.h>

namespace hrms {

constexpr int kHarmonics[] = {1, 3, 5, 7};
constexpr int kNumHarmonics = sizeof(kHarmonics) / sizeof(kHarmonics[0]);
constexpr float kFallbackHz = 50.0f;

/// Frequency used for the filter: measured mains frequency when the voltage
/// channel shows real mains, else the 50 Hz fallback (No AC / no ZMPT).
inline float syncFrequency(bool mainsPresent, float measuredHz) {
  return (mainsPresent && measuredHz >= 47.0f && measuredHz <= 53.0f) ? measuredHz : kFallbackHz;
}

struct Result {
  float rms = NAN;              // sqrt(sum of I_h^2) over kHarmonics
  float h[kNumHarmonics] = {};  // RMS per harmonic
};

/// x: samples (A), tUs: timestamps (µs), n: samples to use (whole cycles of f).
inline Result compute(const float* x, const uint32_t* tUs, int n, float freqHz) {
  Result r;
  if (n < 8 || !(freqHz > 0)) return r;
  double mean = 0;
  for (int k = 0; k < n; k++) mean += x[k];
  mean /= n;
  // Uniform slot from the real timestamps (sampling is paced to 250 µs; windows
  // with gaps > kMaxSampleGapUs are already discarded by the caller).
  const double slotS = (double)(tUs[n - 1] - tUs[0]) / (n - 1) * 1e-6;
  double sum2 = 0;
  for (int j = 0; j < kNumHarmonics; j++) {
    const double w = 2.0 * 3.14159265358979323846 * kHarmonics[j] * freqHz * slotS;
    const float cs = (float)cos(w), sn = (float)sin(w);
    float c = 1.0f, s = 0.0f;  // phasor e^{-j w k}, rotated per sample (no trig in the loop)
    double re = 0, im = 0;
    for (int k = 0; k < n; k++) {
      const float v = (float)(x[k] - mean);
      re += v * c;
      im -= v * s;
      const float c2 = c * cs - s * sn;
      s = s * cs + c * sn;
      c = c2;
      if ((k & 63) == 63) {  // keep |phasor| = 1 (float rounding)
        const float m = 1.0f / sqrtf(c * c + s * s);
        c *= m;
        s *= m;
      }
    }
    const double amp = 2.0 * sqrt(re * re + im * im) / n;
    r.h[j] = (float)(amp / sqrt(2.0));
    sum2 += (double)r.h[j] * r.h[j];
  }
  r.rms = (float)sqrt(sum2);
  return r;
}

}  // namespace hrms
