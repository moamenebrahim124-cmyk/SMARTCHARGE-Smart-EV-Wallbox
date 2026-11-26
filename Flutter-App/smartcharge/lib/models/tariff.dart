import 'dart:convert';

import 'package:flutter/foundation.dart';

/// One residential consumption bracket: (lowerKwh, upperKwh] at [ratePerKwh].
@immutable
class TariffBracket {
  const TariffBracket({required this.upToKwh, required this.ratePerKwh});

  /// Upper bound of the bracket in kWh/month; `null` = no upper bound.
  final double? upToKwh;

  /// EGP per kWh.
  final double ratePerKwh;

  TariffBracket copyWith({double? upToKwh, double? ratePerKwh, bool clearUpper = false}) =>
      TariffBracket(upToKwh: clearUpper ? null : (upToKwh ?? this.upToKwh), ratePerKwh: ratePerKwh ?? this.ratePerKwh);

  Map<String, dynamic> toJson() => {'upTo': upToKwh, 'rate': ratePerKwh};
  static TariffBracket fromJson(Map<String, dynamic> j) =>
      TariffBracket(upToKwh: (j['upTo'] as num?)?.toDouble(), ratePerKwh: (j['rate'] as num).toDouble());

  @override
  bool operator ==(Object other) => other is TariffBracket && other.upToKwh == upToKwh && other.ratePerKwh == ratePerKwh;
  @override
  int get hashCode => Object.hash(upToKwh, ratePerKwh);
}

/// Where a bracket sits in the billing structure (Egyptian residential rules).
enum BracketBand {
  /// Brackets 1–2: only while the month stays within bracket 2.
  protected,

  /// Brackets 3–5: progressive, starting again from 0 kWh (brackets 1–2 lost).
  progressive,

  /// Brackets 6–7: the WHOLE month's consumption is billed at this rate.
  flat,
}

/// How the brackets are applied to a month's total consumption.
enum TierRule {
  /// The regulator's rules (default, unchanged from earlier versions):
  /// protected brackets 1–2, progressive 3–5 from 0 kWh, flat 6–7.
  egyptBands('EGYPT_BANDS', 'Egyptian billing rules'),

  /// Marginal: each kWh is billed at the rate of the bracket it falls in.
  marginal('MARGINAL', 'Marginal per bracket'),

  /// The whole month is billed at the rate of the bracket the total reached.
  wholeAtReachedTier('WHOLE_AT_REACHED', 'Whole month at reached bracket');

  const TierRule(this.wire, this.label);
  final String wire;
  final String label;
  static TierRule fromWire(String? s) => values.firstWhere((r) => r.wire == s, orElse: () => egyptBands);
}

/// Egyptian residential electricity tariff (7 brackets) with the regulator's
/// billing rules:
///
/// * total ≤ b2            → b1 for the first kWh, b2 for the rest (progressive)
/// * b2 < total ≤ b5       → progressive from 0 kWh: b3 up to its limit, then b4, b5
/// * b5 < total ≤ b6       → whole month at the b6 rate
/// * total > b6            → whole month at the b7 rate
///
/// All limits and rates are user-editable (Settings → Electricity tariff).
@immutable
class ElectricityTariff {
  const ElectricityTariff({
    required this.brackets,
    this.monthlyFixedFeeEgp = 0,
    this.source = '',
    this.rule = TierRule.egyptBands,
  }); // exactly 7 brackets (checked in fromJsonString / validate)

  final List<TariffBracket> brackets;

  /// Optional fixed monthly charge (e.g. customer-service fee) in EGP.
  final double monthlyFixedFeeEgp;

  /// Where the numbers come from (shown in the UI).
  final String source;

  /// How the brackets are applied (default: the regulator's rules).
  final TierRule rule;

  static const bandOf = [
    BracketBand.protected, BracketBand.protected,
    BracketBand.progressive, BracketBand.progressive, BracketBand.progressive,
    BracketBand.flat, BracketBand.flat,
  ];

  /// EgyptERA residential tariff effective August 2026 as reconstructed in an
  /// earlier session (Run 7: no longer the default — conflicts with the current
  /// table [egyptCurrentApprox]; selectable by hand, kept as a test fixture).
  /// Per-bracket increases published by the regulator on 1 Aug 2026 applied to
  /// the 2026 schedule (68/78/95/155/195/210/258 pt); the resulting rates
  /// reproduce all eight sample bills the regulator published (±1 EGP).
  static const egyptResidential2026 = ElectricityTariff(
    brackets: [
      TariffBracket(upToKwh: 50, ratePerKwh: 0.68),
      TariffBracket(upToKwh: 100, ratePerKwh: 0.98),
      TariffBracket(upToKwh: 200, ratePerKwh: 1.15),
      TariffBracket(upToKwh: 350, ratePerKwh: 1.73),
      TariffBracket(upToKwh: 650, ratePerKwh: 2.14),
      TariffBracket(upToKwh: 1000, ratePerKwh: 2.41),
      TariffBracket(upToKwh: null, ratePerKwh: 2.74),
    ],
    source: 'EgyptERA residential tariff, Aug 2026',
  );

  /// Run 7 (user decision): residential table BEFORE 1 Aug 2026. Reproduces the
  /// user's July 2026 postpaid bill exactly: 352 kWh → 200×0.95 + 150×1.55 +
  /// 2×1.95 = 426.4 EGP energy + ≈ 35.6 EGP fixed charges = 462.0 EGP.
  static const egyptPreAug2026 = ElectricityTariff(
    brackets: [
      TariffBracket(upToKwh: 50, ratePerKwh: 0.68),
      TariffBracket(upToKwh: 100, ratePerKwh: 0.78),
      TariffBracket(upToKwh: 200, ratePerKwh: 0.95),
      TariffBracket(upToKwh: 350, ratePerKwh: 1.55),
      TariffBracket(upToKwh: 650, ratePerKwh: 1.95),
      TariffBracket(upToKwh: 1000, ratePerKwh: 2.10),
      TariffBracket(upToKwh: null, ratePerKwh: 2.58),
    ],
    source: 'Egyptian residential tariff before 1 Aug 2026 — reproduces your July 2026 bill (462.0 EGP)',
  );

  /// Run 7 (user decision): CURRENT residential table from 1 Aug 2026, ≈ Approx.
  /// (not checked against an official EgyptERA publication or a post-August bill).
  static const egyptCurrentApprox = ElectricityTariff(
    brackets: [
      TariffBracket(upToKwh: 50, ratePerKwh: 0.68),
      TariffBracket(upToKwh: 100, ratePerKwh: 0.87),
      TariffBracket(upToKwh: 200, ratePerKwh: 1.00),
      TariffBracket(upToKwh: 350, ratePerKwh: 1.73),
      TariffBracket(upToKwh: 650, ratePerKwh: 2.18),
      TariffBracket(upToKwh: 1000, ratePerKwh: 2.35),
      TariffBracket(upToKwh: null, ratePerKwh: 2.89),
    ],
    source: '≈ Approx. — Egyptian residential tariff from 1 Aug 2026 (current)',
  );

  double _upper(int i) => brackets[i].upToKwh ?? double.infinity;
  double _lower(int i) => i == 0 ? 0 : _upper(i - 1);
  double rate(int i) => brackets[i].ratePerKwh;

  /// Bracket that prices a month with [totalKwh] (0-based index).
  int bracketIndexFor(double totalKwh) {
    for (var i = 0; i < brackets.length; i++) {
      if (totalKwh <= _upper(i)) return i;
    }
    return brackets.length - 1;
  }

  /// Energy charge in EGP for a month with [totalKwh] (fixed fee excluded).
  double energyCharge(double totalKwh) {
    if (totalKwh <= 0) return 0;
    final i = bracketIndexFor(totalKwh);
    if (rule == TierRule.marginal) return _progressive(totalKwh, 0, brackets.length - 1, startAtZero: true);
    if (rule == TierRule.wholeAtReachedTier) return totalKwh * rate(i);
    switch (bandOf[i]) {
      case BracketBand.protected:
        return _progressive(totalKwh, 0, 1, startAtZero: true);
      case BracketBand.progressive:
        return _progressive(totalKwh, 2, 4, startAtZero: true);
      case BracketBand.flat:
        return totalKwh * rate(i);
    }
  }

  /// Progressive sum over brackets [first]..[last]; when [startAtZero] the
  /// first bracket covers 0..its upper limit.
  double _progressive(double kwh, int first, int last, {required bool startAtZero}) {
    var cost = 0.0;
    for (var i = first; i <= last; i++) {
      final lo = (i == first && startAtZero) ? 0.0 : _lower(i);
      final hi = _upper(i);
      if (kwh <= lo) break;
      cost += ((kwh < hi ? kwh : hi) - lo) * rate(i);
    }
    return cost;
  }

  /// Cost of an EV session: the month's bill with the session minus the bill
  /// without it, given the month-to-date household consumption. Independent
  /// of the time of day (there is no time-of-use pricing).
  double sessionCost({required double monthToDateKwh, required double sessionKwh}) =>
      bill(monthToDateKwh + sessionKwh) - bill(monthToDateKwh);

  /// Total bill in EGP (energy + fixed fee).
  double bill(double totalKwh) => energyCharge(totalKwh) + (totalKwh > 0 ? monthlyFixedFeeEgp : 0);

  /// Price of the next kWh at [totalKwh] within the current bracket (EGP/kWh).
  double marginalRate(double totalKwh) => rate(bracketIndexFor(totalKwh));

  /// Upper limit of the current bracket, or null in the last bracket.
  double? nextThreshold(double totalKwh) {
    final i = bracketIndexFor(totalKwh);
    return brackets[i].upToKwh;
  }

  /// Extra EGP charged for the first kWh above [thresholdKwh] (includes any
  /// re-pricing of the whole month when a protected/flat band is left).
  double crossingCost(double thresholdKwh) => energyCharge(thresholdKwh + 1) - energyCharge(thresholdKwh);

  String rangeLabel(int i) {
    final lo = _lower(i);
    final hi = brackets[i].upToKwh;
    String n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
    return hi == null ? '> ${n(lo)} kWh' : '${n(lo + (i == 0 ? 0 : 1))}–${n(hi)} kWh';
  }

  /// Validation for user edits: strictly increasing limits, positive rates,
  /// last bracket unbounded.
  String? validate() {
    if (brackets.length != 7) return 'Exactly 7 brackets are required';
    var prev = 0.0;
    for (var i = 0; i < brackets.length; i++) {
      final b = brackets[i];
      if (b.ratePerKwh <= 0 || b.ratePerKwh > 50) return 'Bracket ${i + 1}: rate must be between 0 and 50 EGP/kWh';
      if (i < brackets.length - 1) {
        final u = b.upToKwh;
        if (u == null || u <= prev) return 'Bracket ${i + 1}: limit must be greater than ${prev.toStringAsFixed(0)} kWh';
        prev = u;
      } else if (b.upToKwh != null) {
        return 'The last bracket must have no upper limit';
      }
    }
    if (monthlyFixedFeeEgp < 0) return 'Fixed fee cannot be negative';
    return null;
  }

  ElectricityTariff copyWith({List<TariffBracket>? brackets, double? monthlyFixedFeeEgp, String? source, TierRule? rule}) =>
      ElectricityTariff(
        brackets: brackets ?? this.brackets,
        monthlyFixedFeeEgp: monthlyFixedFeeEgp ?? this.monthlyFixedFeeEgp,
        source: source ?? this.source,
        rule: rule ?? this.rule,
      );

  String toJsonString() => jsonEncode({
        'brackets': [for (final b in brackets) b.toJson()],
        'fee': monthlyFixedFeeEgp,
        'source': source,
        'rule': rule.wire,
      });

  static ElectricityTariff? fromJsonString(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      final list = [for (final b in j['brackets'] as List) TariffBracket.fromJson(b as Map<String, dynamic>)];
      if (list.length != 7) return null;
      final t = ElectricityTariff(
        brackets: list,
        monthlyFixedFeeEgp: (j['fee'] as num?)?.toDouble() ?? 0,
        source: j['source'] as String? ?? 'Custom',
        rule: TierRule.fromWire(j['rule'] as String?),
      );
      return t.validate() == null ? t : null;
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ElectricityTariff &&
      listEquals(other.brackets, brackets) &&
      other.monthlyFixedFeeEgp == monthlyFixedFeeEgp &&
      other.rule == rule;
  @override
  int get hashCode => Object.hash(Object.hashAll(brackets), monthlyFixedFeeEgp, rule);
}
