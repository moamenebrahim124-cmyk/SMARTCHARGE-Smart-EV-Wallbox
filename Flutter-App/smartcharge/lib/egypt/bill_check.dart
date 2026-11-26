import 'package:flutter/foundation.dart';

import '../models/tariff_versions.dart';
import 'household_profile.dart';

/// Status of one bill-month check.
enum BillCheckStatus {
  match('MATCH'),

  /// Error above tolerance: the tariff or the rule is flagged as unverified
  /// (numbers are never tuned silently).
  mismatch('MISMATCH — TARIFF/RULE UNVERIFIED'),

  noAmount('NO AMOUNT ON BILL'),

  /// Coded meter without a known flat rate.
  noRate('NO CODED RATE');

  const BillCheckStatus(this.label);
  final String label;
}

@immutable
class BillCheckRow {
  const BillCheckRow({required this.bill, required this.computed, required this.status});
  final BillEntry bill;
  final MonthlyBill? computed;
  final BillCheckStatus status;
  double? get errorEgp => (computed == null || bill.amountEgp == null) ? null : computed!.totalEgp - bill.amountEgp!;
  double? get errorPct => (errorEgp == null || bill.amountEgp == null || bill.amountEgp == 0) ? null : 100 * errorEgp! / bill.amountEgp!;
}

/// Recomputes each bill month from its kWh with the tariff valid in that month
/// and compares with the amount on the bill.
abstract final class BillCheck {
  /// Tolerance: max(2 EGP, 2 %) — rounding, stamp/TV fees not modelled.
  static bool withinTolerance(double errorEgp, double amount) => errorEgp.abs() <= 2 || errorEgp.abs() <= 0.02 * amount;

  static List<BillCheckRow> run(List<BillEntry> bills, BillCalculator calc) {
    final rows = <BillCheckRow>[];
    final sorted = [...bills]..sort((a, b) => a.month.compareTo(b.month));
    for (final b in sorted) {
      final c = calc.bill(b.year, b.monthNumber, b.kwh);
      BillCheckStatus st;
      if (c == null) {
        st = BillCheckStatus.noRate;
      } else if (b.amountEgp == null) {
        st = BillCheckStatus.noAmount;
      } else {
        st = withinTolerance(c.totalEgp - b.amountEgp!, b.amountEgp!) ? BillCheckStatus.match : BillCheckStatus.mismatch;
      }
      rows.add(BillCheckRow(bill: b, computed: c, status: st));
    }
    return rows;
  }

  /// True when at least one comparable month is outside tolerance.
  static bool tariffUnverified(List<BillCheckRow> rows) => rows.any((r) => r.status == BillCheckStatus.mismatch);
}
