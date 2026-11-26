import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/tariff.dart';
import 'forecast_model.dart';

/// Monthly household consumption forecast (Run 3, Phase F2).
///
/// Dart port of edge_ai/training/train_forecast.py::predict (same golden
/// vectors as the backend port cloud/lib/forecast.js). The kWh → tier step uses
/// the app's existing [ElectricityTariff] (bracketIndexFor), so the tier rule
/// lives in one place. Always an ESTIMATE; trained on public UCI data.
@immutable
class ForecastModel {
  const ForecastModel({
    required this.version,
    required this.labels,
    required this.dowFactor,
    required this.trend,
    required this.levelWindow,
    required this.relErrQuantiles,
  });

  final String version;
  final List<String> labels;
  final List<double> dowFactor; // Monday = 0
  final List<double> trend; // per calendar month
  final int levelWindow; // 0 = all observed days
  final Map<int, (double, double)> relErrQuantiles;

  static final ForecastModel bundled = ForecastModel.fromJson(jsonDecode(forecastModelJson) as Map<String, dynamic>);

  factory ForecastModel.fromJson(Map<String, dynamic> j) => ForecastModel(
        version: j['version'] as String,
        labels: [for (final l in j['labels'] as List) l as String],
        dowFactor: [for (final x in j['dow_factor'] as List) (x as num).toDouble()],
        trend: [for (final x in j['trend'] as List) (x as num).toDouble()],
        levelWindow: (j['level_window'] as num?)?.toInt() ?? 7,
        relErrQuantiles: {
          for (final e in (j['rel_err_quantiles'] as Map<String, dynamic>).entries)
            int.parse(e.key): (((e.value as List)[0] as num).toDouble(), ((e.value as List)[1] as num).toDouble()),
        },
      );
}

@immutable
class MonthlyForecast {
  const MonthlyForecast({
    required this.mtdKwh,
    required this.daysElapsed,
    required this.daysInPeriod,
    required this.predictedKwh,
    required this.lowKwh,
    required this.highKwh,
    required this.modelVersion,
    required this.labels,
    this.currentBracket,
    this.predictedBracket,
    this.boundaryKwh,
    this.inputSource = 'MANUAL',
  });

  final double mtdKwh;
  final int daysElapsed;
  final int daysInPeriod;
  final double predictedKwh, lowKwh, highKwh;
  final String modelVersion;
  final List<String> labels;

  /// 0-based tariff brackets (null when no tariff applied).
  final int? currentBracket, predictedBracket;

  /// Upper limit of the current bracket (the boundary that would be crossed).
  final double? boundaryKwh;
  final String inputSource;

  bool get crossesTier => currentBracket != null && predictedBracket != null && predictedBracket! > currentBracket!;

  /// Daily kWh of a period from its start date: [daily] = days 1..k, k >= 1.
  static MonthlyForecast predict(
    List<double> daily, {
    required DateTime periodStart,
    int? daysInPeriod,
    ForecastModel? model,
    ElectricityTariff? tariff,
    String inputSource = 'MANUAL',
  }) {
    final m = model ?? ForecastModel.bundled;
    // Calendar days in UTC: local-time differences across a DST change are not whole days.
    final start = DateTime.utc(periodStart.year, periodStart.month, periodStart.day);
    final ndays = daysInPeriod ?? DateTime.utc(start.year, start.month + 1, start.day).difference(start).inDays;
    final k = daily.length;
    if (k < 1 || k >= ndays) throw ArgumentError('days elapsed must be 1..${ndays - 1}');
    int dow(int j) => DateTime.utc(start.year, start.month, start.day + j).weekday - 1; // Monday = 0
    final n = m.levelWindow <= 0 ? k : math.min(k, m.levelWindow);
    var lvl = 0.0;
    for (var j = k - n; j < k; j++) {
      lvl += daily[j] / m.dowFactor[dow(j)];
    }
    lvl /= n;
    final tr = m.trend[start.month - 1];
    var rest = 0.0;
    for (var j = k; j < ndays; j++) {
      rest += lvl * m.dowFactor[dow(j)] * (1 + tr * (j - k + 1) / 30.0);
    }
    final mtd = daily.fold<double>(0, (a, b) => a + b);
    final pred = mtd + rest;
    final q = m.relErrQuantiles[math.min(k, 28)];
    final lo = q == null ? pred : pred * (1 + q.$1);
    final hi = q == null ? pred : pred * (1 + q.$2);
    return MonthlyForecast(
      mtdKwh: mtd,
      daysElapsed: k,
      daysInPeriod: ndays,
      predictedKwh: pred,
      lowKwh: math.max(mtd, lo),
      highKwh: math.max(mtd, hi),
      modelVersion: m.version,
      labels: m.labels,
      currentBracket: tariff?.bracketIndexFor(mtd),
      predictedBracket: tariff?.bracketIndexFor(pred),
      boundaryKwh: tariff?.nextThreshold(mtd),
      inputSource: inputSource,
    );
  }

  /// When only a month-to-date total is known: spread evenly over the elapsed days.
  static MonthlyForecast fromTotal(
    double mtdKwh,
    int daysElapsed, {
    required DateTime periodStart,
    int? daysInPeriod,
    ElectricityTariff? tariff,
    String inputSource = 'MANUAL',
  }) =>
      predict(List.filled(daysElapsed, mtdKwh / daysElapsed),
          periodStart: periodStart, daysInPeriod: daysInPeriod, tariff: tariff, inputSource: inputSource);
}
