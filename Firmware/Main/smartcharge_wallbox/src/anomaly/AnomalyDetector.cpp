#include "AnomalyDetector.h"

#include <math.h>

#include "AnomalyModel.h"

namespace anomaly {

void Detector::reset() {
  fx_.reset();
  rules_.reset();
  r_ = Result{};
  age_ = 0;
}

// u = sign(x) * ln(1 + |x| / s0);  z = clip((u - mean) / std, +-zclip)
void Detector::standardize(const float x[], float z[]) {
  for (int k = 0; k < model::kNumFeatures; k++) {
    const float a = fabsf(x[k]);
    const float u = (x[k] < 0 ? -1.0f : (x[k] > 0 ? 1.0f : 0.0f)) * log1pf(a / model::kS0[k]);
    float v = (u - model::kMean[k]) / model::kStd[k];
    if (v > model::kZClip) v = model::kZClip;
    if (v < -model::kZClip) v = -model::kZClip;
    z[k] = v;
  }
}

float Detector::rawScore(const float z[]) {
#if ANOMALY_MODEL_KMEANS
  float best = INFINITY;
  for (int c = 0; c < model::kClusters; c++) {
    float d = 0;
    for (int k = 0; k < model::kNumFeatures; k++) {
      const float e = z[k] - model::kCentroids[c][k];
      d += e * e;
    }
    if (d < best) best = d;
  }
  return best;
#else
  // Autoencoder: dense layers, tanh between them, linear output; score = MSE.
  float a[model::kMaxWidth], b[model::kMaxWidth];
  for (int k = 0; k < model::kNumFeatures; k++) a[k] = z[k];
  int w = model::kNumFeatures;
  for (int l = 0; l < model::kLayers; l++) {
    const int out = model::kLayerOut[l];
    for (int j = 0; j < out; j++) {
      float acc = model::kBias[model::kBiasOff[l] + j];
      for (int i = 0; i < w; i++) acc += a[i] * model::kWeight[model::kWeightOff[l] + i * out + j];
      b[j] = l < model::kLayers - 1 ? tanhf(acc) : acc;
    }
    for (int j = 0; j < out; j++) a[j] = b[j];
    w = out;
  }
  float mse = 0;
  for (int k = 0; k < model::kNumFeatures; k++) mse += (a[k] - z[k]) * (a[k] - z[k]);
  return mse / model::kNumFeatures;
#endif
}

uint8_t Detector::treeClass(const float z[]) {
  int n = 0;
  while (model::kTreeLeft[n] >= 0) n = z[model::kTreeFeature[n]] <= model::kTreeThreshold[n] ? model::kTreeLeft[n] : model::kTreeRight[n];
  return model::kTreeClass[n];
}

const Result& Detector::push(const Frame& frame) {
  Result r;
  r.f = fx_.push(frame);
  r.flags = rules_.step(frame, r.f);
  age_ = r.f.underLoad ? (uint16_t)(age_ < 65535 ? age_ + 1 : age_) : 0;
  r.loadAge = age_;
  if (r.f.underLoad && age_ >= model::kWarmupS) {
    // Same order as model::kFeatureNames: rstd_i10, slope_vi10, vstd10, itrend60.
    const float x[model::kNumFeatures] = {r.f.rstdI10, r.f.slopeVi10, r.f.vstd10,
                                          age_ >= model::kTrendAgeS ? r.f.itrend60 : 0.0f};
    float z[model::kNumFeatures];
    standardize(x, z);
    r.score = rawScore(z) / model::kThreshold;
    r.mlAnomalous = r.score >= 1.0f;
    if (r.mlAnomalous) r.mlClass = treeClass(z);
  }
  if (r.flags & kSafetyFlags) r.cls = Rules::classOf(r.flags & kSafetyFlags);
  else if (r.mlAnomalous && r.mlClass) r.cls = r.mlClass;
  else if (r.flags) r.cls = Rules::classOf(r.flags);
  else if (r.mlAnomalous) r.cls = kCurrentFluctuation;  // tree said normal: generic pattern anomaly
  r.anomalous = r.mlAnomalous || r.flags;
  r_ = r;
  return r_;
}

}  // namespace anomaly
