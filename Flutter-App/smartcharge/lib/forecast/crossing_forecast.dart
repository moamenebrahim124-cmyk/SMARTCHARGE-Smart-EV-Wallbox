import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'forecast_v2_model.dart';

/// Run 4 monthly forecast with segment-crossing probabilities (Dart port of
/// edge_ai/training/train_forecast_egypt.py::predict_shipped, same golden vectors).
///
/// Shipped kind is decided by the pipeline: the weather model did not beat
/// linear extrapolation on real consumption data, so the bundled model is the
/// baseline (MTD / k × days) plus empirical month-end error quantiles from the
/// MODELED Egyptian household. Always an ESTIMATE.
@immutable
class CrossingForecastModel {
  const CrossingForecastModel({
    required this.version,
    required this.kind,
    required this.labels,
    required this.errQLevels,
    required this.relErrQuantiles,
    required this.boundariesKwh,
    required this.decision,
  });

  final String version;
  final String kind; // "naive" | "weather"
  final List<String> labels;
  final List<double> errQLevels;
  final Map<int, List<double>> relErrQuantiles;
  final List<double> boundariesKwh;
  final String decision;

  static final CrossingForecastModel bundled =
      CrossingForecastModel.fromJson(jsonDecode(forecastV2ModelJson) as Map<String, dynamic>);

  factory CrossingForecastModel.fromJson(Map<String, dynamic> j) => CrossingForecastModel(
        version: j['version'] as String,
        kind: j['kind'] as String,
        labels: [for (final l in j['labels'] as List) l as String],
        errQLevels: [for (final x in j['err_q_levels'] as List) (x as num).toDouble()],
        relErrQuantiles: {
          for (final e in (j['rel_err_quantiles'] as Map<String, dynamic>).entries)
            int.parse(e.key): [for (final x in e.value as List) (x as num).toDouble()],
        },
        boundariesKwh: [for (final x in j['boundaries_kwh'] as List) (x as num).toDouble()],
        decision: j['decision'] as String,
      );
}

@immutable
class CrossingForecast {
  const CrossingForecast({required this.mtdKwh, required this.predictedKwh, required this.lowKwh, required this.highKwh, required this.pExceed, required this.model});
  final double mtdKwh, predictedKwh, lowKwh, highKwh;

  /// Boundary kWh → probability that the month total exceeds it.
  final Map<double, double> pExceed;
  final CrossingForecastModel model;

  /// The first boundary above the month-to-date total.
  double? get nextBoundary => pExceed.keys.where((b) => b >= mtdKwh).fold<double?>(null, (a, b) => a == null || b < a ? b : a);
}

/// Linear interpolation with clamped tails (numpy.interp semantics).
double _interp(double x, List<double> xs, List<double> ys, double left, double right) {
  if (x < xs.first) return left;
  if (x > xs.last) return right;
  for (var i = 1; i < xs.length; i++) {
    if (x <= xs[i]) {
      final dx = xs[i] - xs[i - 1];
      return dx <= 0 ? ys[i] : ys[i - 1] + (ys[i] - ys[i - 1]) * (x - xs[i - 1]) / dx;
    }
  }
  return right;
}

double crossingProbability(double predicted, double mtd, List<double> relQ, List<double> qLevels, double boundary) {
  if (mtd > boundary) return 1.0;
  final totals = <double>[];
  var run = double.negativeInfinity;
  for (final e in relQ) {
    run = math.max(run, math.max(mtd, predicted * (1 + e)));
    totals.add(run);
  }
  return 1.0 - _interp(boundary, totals, qLevels, 0.025, 0.975);
}

/// [daily] = household kWh per elapsed day of the billing month (>= 1 day).
CrossingForecast predictCrossing(List<double> daily, int daysInMonth, {CrossingForecastModel? model}) {
  final m = model ?? CrossingForecastModel.bundled;
  if (m.kind != 'naive') {
    throw UnsupportedError('bundled app port supports the shipped baseline only (kind=${m.kind})');
  }
  final k = daily.length;
  final mtd = daily.fold<double>(0, (a, b) => a + b);
  final pred = mtd / k * daysInMonth;
  final q = m.relErrQuantiles[math.min(k, 28)]!;
  final i10 = m.errQLevels.indexWhere((x) => (x - 0.1).abs() < 1e-9);
  final i90 = m.errQLevels.indexWhere((x) => (x - 0.9).abs() < 1e-9);
  return CrossingForecast(
    mtdKwh: mtd,
    predictedKwh: pred,
    lowKwh: math.max(mtd, pred * (1 + q[i10])),
    highKwh: math.max(mtd, pred * (1 + q[i90])),
    pExceed: {for (final b in m.boundariesKwh) b: crossingProbability(pred, mtd, q, m.errQLevels, b)},
    model: m,
  );
}

/// Convenience for the app: month-to-date total spread evenly over the elapsed days.
CrossingForecast predictCrossingFromTotal(double mtdKwh, int daysElapsed, int daysInMonth) {
  final k = math.max(1, daysElapsed);
  return predictCrossing(List.filled(k, mtdKwh / k), daysInMonth);
}
