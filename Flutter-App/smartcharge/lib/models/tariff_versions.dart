import 'package:flutter/foundation.dart';

import 'tariff.dart';

/// How a tariff table's numbers were checked.
enum TariffVerification {
  /// Reproduces the user's own bill (Run 7: July 2026, 352 kWh → 462.0 EGP).
  userBill('VERIFIED WITH YOUR JULY 2026 BILL'),

  /// Reproduced the regulator's published sample bills (earlier session); not
  /// re-checked against an official table in Run 4.
  sampleBills('VERIFIED AGAINST SAMPLE BILLS'),

  /// Approximate (Run 7: replaces PRESS-REPORTED): the current table chosen by
  /// the user, not yet checked against a bill of that period.
  approx('≈ Approx.'),

  /// Conflicts with the current table; never selected automatically.
  conflicting('≈ Approx. — CONFLICTS WITH THE CURRENT TABLE (manual only)');

  const TariffVerification(this.label);
  final String label;
}

/// Meter type on the household connection.
enum MeterType {
  prepaid('prepaid'),
  postpaid('postpaid'),

  /// "Coded" meter (عداد كودي): one flat rate for all kWh.
  coded('coded');

  const MeterType(this.wire);
  final String wire;
  static MeterType? fromWire(String? s) => values.where((m) => m.wire == s).firstOrNull;
}

/// One residential tariff table valid from [effectiveFrom] (inclusive) until
/// [effectiveTo] (inclusive, null = open-ended). Bills are computed with the
/// table valid in the billed month.
@immutable
class TariffVersion {
  const TariffVersion({
    required this.id,
    required this.effectiveFrom,
    this.effectiveTo,
    required this.tariff,
    required this.source,
    required this.verification,
    this.codedFlatRateEgp,
    this.autoSelect = true,
  });

  final String id;
  final DateTime effectiveFrom;
  final DateTime? effectiveTo;
  final ElectricityTariff tariff;
  final String source;
  final TariffVerification verification;

  /// Flat EGP/kWh for coded meters (null = not published / unknown: configure it).
  final double? codedFlatRateEgp;

  /// Whether [TariffBook.forMonth] may pick this version (conflicting tables: never).
  final bool autoSelect;

  bool coversMonth(int year, int month) {
    final first = DateTime(year, month);
    final from = DateTime(effectiveFrom.year, effectiveFrom.month);
    if (first.isBefore(from)) return false;
    final to = effectiveTo;
    return to == null || !first.isAfter(DateTime(to.year, to.month));
  }
}

/// The versioned tariff tables known to the app. Prices must be re-verified
/// whenever the government changes them.
abstract final class TariffBook {
  /// Table valid BEFORE 1 Aug 2026 (April 2026 schedule, Youm7 2026-04-04 /
  /// Ahram Business). Run 7: reproduces the user's July 2026 bill exactly
  /// (352 kWh → 426.4 EGP energy + ≈ 35.6 EGP fixed = 462.0 EGP).
  static final apr2026Press = TariffVersion(
    id: 'EG-RES-2026-04-PRESS',
    effectiveFrom: DateTime(2026, 4),
    effectiveTo: DateTime(2026, 7, 31),
    tariff: ElectricityTariff.egyptPreAug2026,
    source: 'April 2026 schedule (youm7.com 2026-04-04; business.ahram.org.eg/News/78077); reproduces your July 2026 bill',
    verification: TariffVerification.userBill,
    codedFlatRateEgp: 2.74,
  );

  /// Run 7 (user decision): the CURRENT table from 1 Aug 2026, ≈ Approx. Same
  /// numbers as the Run 4 brief table; selected automatically from August 2026.
  static final aug2026Current = TariffVersion(
    id: 'EG-RES-2026-08-CURRENT-APPROX',
    effectiveFrom: DateTime(2026, 8),
    tariff: ElectricityTariff.egyptCurrentApprox,
    source: 'Current Egyptian residential tariff from 1 Aug 2026 (user decision, Run 7) — ≈ Approx., verify with a post-August bill',
    verification: TariffVerification.approx,
  );

  /// Earlier reconstruction of the August 2026 EgyptERA table (reproduced the
  /// regulator's 8 sample bills ±1 EGP in an earlier session). Run 7: conflicts
  /// with the current table; selectable by hand only.
  static final aug2026EgyptEra = TariffVersion(
    id: 'EG-RES-2026-08-EGYPTERA',
    effectiveFrom: DateTime(2026, 8),
    tariff: ElectricityTariff.egyptResidential2026,
    source: 'EgyptERA residential tariff Aug 2026 as reconstructed earlier (handoff §8b) — conflicts with the current table',
    verification: TariffVerification.conflicting,
    autoSelect: false,
  );

  /// The Run 4 brief table became the current table in Run 7 (same numbers).
  static TariffVersion get run4BriefTable => aug2026Current;
  static const _legacyIds = {'EG-RES-2026-BRIEF-UNVERIFIED': 'EG-RES-2026-08-CURRENT-APPROX'};

  static final all = <TariffVersion>[apr2026Press, aug2026Current, aug2026EgyptEra];

  static TariffVersion? byId(String? id) => all.where((v) => v.id == (_legacyIds[id] ?? id)).firstOrNull;

  /// Latest auto-selectable version covering the month (null before April 2026).
  static TariffVersion? forMonth(int year, int month) {
    TariffVersion? best;
    for (final v in all) {
      if (!v.autoSelect || !v.coversMonth(year, month)) continue;
      if (best == null || v.effectiveFrom.isAfter(best.effectiveFrom)) best = v;
    }
    return best;
  }

  /// Version for a month, falling back to the earliest known table for older months.
  static TariffVersion forMonthOrEarliest(int year, int month) => forMonth(year, month) ?? apr2026Press;

  /// ≈ Fixed monthly charges (customer-service / stamp fees) implied by the
  /// user's July 2026 bill: 462.0 − 426.4 = 35.6 EGP (Run 7). Used when the
  /// household profile has no fee and no bill with an amount to derive it from.
  static const approxFixedChargesEgp = 35.6;
}

/// Bill for one month: segmented tariff (or coded flat rate) + service fee.
@immutable
class MonthlyBill {
  const MonthlyBill({required this.kwh, required this.energyEgp, required this.feeEgp, required this.version, required this.meterType});
  final double kwh;
  final double energyEgp;
  final double feeEgp;
  final TariffVersion version;
  final MeterType meterType;
  double get totalEgp => energyEgp + feeEgp;
}

/// Computes bills with the tariff valid in the billed month.
class BillCalculator {
  const BillCalculator({this.rule = TierRule.egyptBands, this.serviceFeeEgp = 0, this.meterType = MeterType.prepaid, this.codedRateOverride, this.versionOverride});

  final TierRule rule;
  final double serviceFeeEgp;
  final MeterType meterType;

  /// User-entered coded flat rate (takes precedence over the table's value).
  final double? codedRateOverride;

  /// Force one table for every month (user choice); null = by month.
  final TariffVersion? versionOverride;

  TariffVersion versionFor(int year, int month) => versionOverride ?? TariffBook.forMonthOrEarliest(year, month);

  /// Null when a coded meter has no known flat rate.
  MonthlyBill? bill(int year, int month, double kwh) {
    final v = versionFor(year, month);
    double energy;
    if (meterType == MeterType.coded) {
      final r = codedRateOverride ?? v.codedFlatRateEgp;
      if (r == null) return null;
      energy = kwh * r;
    } else {
      energy = v.tariff.copyWith(rule: rule, monthlyFixedFeeEgp: 0).energyCharge(kwh);
    }
    return MonthlyBill(kwh: kwh, energyEgp: energy, feeEgp: kwh > 0 ? serviceFeeEgp : 0, version: v, meterType: meterType);
  }
}
