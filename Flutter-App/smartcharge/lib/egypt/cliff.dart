import 'package:flutter/foundation.dart';

import '../models/tariff.dart';

/// Segment "cliff" analysis for one EV session (Egyptian segmented billing).
///
/// Crossing a segment boundary re-prices the WHOLE month (e.g. above 650 kWh
/// every kWh is billed at the 651–1000 price), so one session can raise the
/// bill far more than its own kWh × the current price. There is no
/// time-of-use pricing: the only advice is HOW MUCH to charge this month.
@immutable
class CliffAnalysis {
  const CliffAnalysis({
    required this.monthToDateKwh,
    required this.sessionKwh,
    required this.sessionCostEgp,
    required this.atCurrentRateEgp,
    required this.boundariesCrossed,
    required this.nextBoundaryKwh,
    required this.kwhToNextBoundary,
  });

  /// Household + EV kWh this month before the session.
  final double monthToDateKwh;
  final double sessionKwh;

  /// bill(H + E) − bill(H) [EGP].
  final double sessionCostEgp;

  /// E × the current marginal price — what the session "looks like" it costs.
  final double atCurrentRateEgp;

  /// Bracket limits passed by the session (kWh), ascending.
  final List<double> boundariesCrossed;

  /// The next bracket limit above the month-to-date total (null in the top bracket).
  final double? nextBoundaryKwh;

  /// kWh that can still be charged this month before [nextBoundaryKwh].
  final double? kwhToNextBoundary;

  bool get crossesBoundary => boundariesCrossed.isNotEmpty;

  /// Extra EGP caused by re-pricing (cost above E × current rate).
  double get cliffExtraEgp => sessionCostEgp - atCurrentRateEgp;

  /// A cliff worth a warning: a boundary is crossed and the re-pricing adds
  /// at least 5 EGP or 10 % on top of the session's apparent cost.
  bool get isCliff => crossesBoundary && cliffExtraEgp >= 5 && cliffExtraEgp >= 0.1 * atCurrentRateEgp;

  static CliffAnalysis of(ElectricityTariff t, {required double monthToDateKwh, required double sessionKwh}) {
    final h = monthToDateKwh < 0 ? 0.0 : monthToDateKwh;
    final e = sessionKwh < 0 ? 0.0 : sessionKwh;
    final crossed = <double>[
      for (final b in t.brackets)
        if (b.upToKwh != null && b.upToKwh! >= h && b.upToKwh! < h + e) b.upToKwh!,
    ];
    final next = t.nextThreshold(h);
    return CliffAnalysis(
      monthToDateKwh: h,
      sessionKwh: e,
      sessionCostEgp: t.sessionCost(monthToDateKwh: h, sessionKwh: e),
      atCurrentRateEgp: e * t.marginalRate(h),
      boundariesCrossed: crossed,
      nextBoundaryKwh: next,
      kwhToNextBoundary: next == null ? null : (next - h).clamp(0, double.infinity).toDouble(),
    );
  }
}

/// Run 7: the 650 kWh cliff for the whole billing month. Up to 650 kWh the
/// month is billed progressively (0–200, 201–350, 351–650); above it EVERY kWh
/// of the month is billed at the 651–1000 rate. All values are ≈ Approx.
/// (projected household kWh is modeled, the current tariff is approximate).
@immutable
class Cliff650 {
  const Cliff650({
    required this.boundaryKwh,
    required this.monthToDateKwh,
    required this.projectedKwh,
    required this.flatRateEgp,
    required this.jumpEgp,
    required this.extraEgp,
  });

  static const kwh = 650.0;

  /// Warn this many kWh before the projected month reaches 650 kWh.
  static const warnMarginKwh = 50.0;

  final double boundaryKwh;
  final double monthToDateKwh;
  final double projectedKwh;

  /// Rate applied to the whole month above the boundary [EGP/kWh].
  final double flatRateEgp;

  /// What the first kWh above 650 adds: energy(651) − energy(650) [EGP].
  final double jumpEgp;

  /// For a projection above 650: bill(projected) − (energy(650) + extra kWh ×
  /// the 351–650 rate), i.e. the cost of the re-pricing [EGP]; 0 otherwise.
  final double extraEgp;

  bool get exceeds => projectedKwh > boundaryKwh;
  bool get near => !exceeds && projectedKwh >= boundaryKwh - warnMarginKwh;
  bool get warn => exceeds || near;

  /// kWh left this month before 650 kWh (0 when already above).
  double get headroomKwh => (boundaryKwh - monthToDateKwh).clamp(0, double.infinity).toDouble();

  /// Null when the tariff has no 650 kWh boundary followed by a flat band.
  static Cliff650? of(ElectricityTariff t, {required double monthToDateKwh, required double projectedKwh}) {
    final i = t.brackets.indexWhere((b) => b.upToKwh == kwh);
    if (i < 0 || i + 1 >= t.brackets.length || ElectricityTariff.bandOf[i + 1] != BracketBand.flat) return null;
    final flat = t.rate(i + 1);
    final at = t.energyCharge(kwh);
    final p = projectedKwh < 0 ? 0.0 : projectedKwh;
    final extra = p > kwh ? t.energyCharge(p) - (at + (p - kwh) * t.rate(i)) : 0.0;
    return Cliff650(
      boundaryKwh: kwh,
      monthToDateKwh: monthToDateKwh < 0 ? 0 : monthToDateKwh,
      projectedKwh: p,
      flatRateEgp: flat,
      jumpEgp: t.energyCharge(kwh + 1) - at,
      extraEgp: extra < 0 ? 0 : extra,
    );
  }
}
