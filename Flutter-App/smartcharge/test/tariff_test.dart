import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/tariff.dart';

void main() {
  const t = ElectricityTariff.egyptResidential2026;

  test('reproduces the EgyptERA sample bills published 1 Aug 2026 (±1 EGP)', () {
    // kWh/month → bill paid by the customer (energy charge), per the regulator.
    const samples = {50: 34.0, 100: 83.0, 200: 230.0, 300: 403.0, 400: 597.0, 500: 811.0, 600: 1025.0, 1000: 2410.0, 2000: 5480.0};
    samples.forEach((kwh, egp) {
      expect(t.energyCharge(kwh.toDouble()), closeTo(egp, 1.0), reason: '$kwh kWh');
    });
  });

  test('bracket boundaries are inclusive of the upper limit', () {
    expect(t.bracketIndexFor(0), 0);
    expect(t.bracketIndexFor(50), 0);
    expect(t.bracketIndexFor(50.01), 1);
    expect(t.bracketIndexFor(100), 1);
    expect(t.bracketIndexFor(100.01), 2);
    expect(t.bracketIndexFor(650), 4);
    expect(t.bracketIndexFor(651), 5);
    expect(t.bracketIndexFor(1000), 5);
    expect(t.bracketIndexFor(1000.5), 6);
  });

  test('leaving the protected band re-prices the whole month from 0 kWh', () {
    // 100 kWh: 50×0.68 + 50×0.98 = 83; 101 kWh: 101×1.15 = 116.15.
    expect(t.energyCharge(100), closeTo(83, 1e-9));
    expect(t.energyCharge(101), closeTo(116.15, 1e-9));
    expect(t.crossingCost(100), closeTo(33.15, 1e-9));
  });

  test('above 650 kWh the whole month is billed at one flat rate', () {
    expect(t.energyCharge(700), closeTo(700 * 2.41, 1e-9));
    expect(t.energyCharge(1500), closeTo(1500 * 2.74, 1e-9));
    // 650 → 200×1.15 + 150×1.73 + 300×2.14 = 1131.5; 651 → 651×2.41.
    expect(t.crossingCost(650), closeTo(651 * 2.41 - 1131.5, 1e-9));
  });

  test('progressive band adds each bracket on top of the previous', () {
    expect(t.energyCharge(250), closeTo(200 * 1.15 + 50 * 1.73, 1e-9));
    expect(t.marginalRate(250), 1.73);
    expect(t.nextThreshold(250), 350);
    expect(t.nextThreshold(1200), isNull);
  });

  test('fixed fee is added once when there is consumption', () {
    final f = t.copyWith(monthlyFixedFeeEgp: 10);
    expect(f.bill(0), 0);
    expect(f.bill(100), closeTo(93, 1e-9));
  });

  test('validation rejects non-increasing limits, bad rates and a bounded last bracket', () {
    expect(t.validate(), isNull);
    final b = [...t.brackets];
    b[3] = b[3].copyWith(upToKwh: 150); // below bracket 3's 200
    expect(t.copyWith(brackets: b).validate(), contains('Bracket 4'));
    final r = [...t.brackets]..[0] = t.brackets[0].copyWith(ratePerKwh: 0);
    expect(t.copyWith(brackets: r).validate(), contains('Bracket 1'));
    final l = [...t.brackets]..[6] = const TariffBracket(upToKwh: 5000, ratePerKwh: 3);
    expect(t.copyWith(brackets: l).validate(), contains('last bracket'));
  });

  test('JSON round trip; invalid JSON falls back to null', () {
    final custom = t.copyWith(monthlyFixedFeeEgp: 5, source: 'x');
    expect(ElectricityTariff.fromJsonString(custom.toJsonString()), custom);
    expect(ElectricityTariff.fromJsonString('not json'), isNull);
    expect(ElectricityTariff.fromJsonString('{"brackets":[]}'), isNull);
  });

  test('range labels', () {
    expect(t.rangeLabel(0), '0–50 kWh');
    expect(t.rangeLabel(2), '101–200 kWh');
    expect(t.rangeLabel(6), '> 1000 kWh');
  });
}
