import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/egypt/approx_household.dart';
import 'package:smartcharge/egypt/approx_monthly_kwh.dart';
import 'package:smartcharge/egypt/bill_check.dart';
import 'package:smartcharge/egypt/cliff.dart';
import 'package:smartcharge/egypt/household_profile.dart';
import 'package:smartcharge/l10n/l10n.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/models/tariff_versions.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/screens/egypt/cliff_card.dart';
import 'package:smartcharge/widgets/common/data_badge.dart';

// Run 7: bill calibration, tariff tables, "≈ Approx." / "تقريباً" label, 650 kWh cliff.
void main() {
  const july = BillEntry(month: '2026-07', kwh: 352, amountEgp: 462.0);

  group('tariff tables (Run 7 decision)', () {
    test('July 2026 bill reproduces 462.0 EGP with the pre-August table', () {
      const calc = BillCalculator(meterType: MeterType.postpaid, serviceFeeEgp: TariffBook.approxFixedChargesEgp);
      final b = calc.bill(2026, 7, 352)!;
      expect(b.version.id, TariffBook.apr2026Press.id);
      expect(b.energyEgp, closeTo(200 * 0.95 + 150 * 1.55 + 2 * 1.95, 1e-9));
      expect(b.energyEgp, closeTo(426.4, 1e-9));
      expect(b.totalEgp, closeTo(462.0, 1e-9));
      final rows = BillCheck.run(const [july], calc);
      expect(rows.single.status, BillCheckStatus.match);
      expect(rows.single.errorEgp, closeTo(0, 1e-9));
      expect(TariffBook.apr2026Press.verification, TariffVerification.userBill);
    });

    test('fixed monthly charges ≈ 35.6 EGP = 462.0 − 426.4', () {
      expect(TariffBook.approxFixedChargesEgp, closeTo(462.0 - 426.4, 1e-9));
    });

    test('pre-August table: 0.68/0.78 | 0.95/1.55/1.95 | 2.10 | 2.58', () {
      const t = ElectricityTariff.egyptPreAug2026;
      expect(t.energyCharge(50), closeTo(34, 1e-9));
      expect(t.energyCharge(100), closeTo(50 * 0.68 + 50 * 0.78, 1e-9));
      expect(t.energyCharge(200), closeTo(200 * 0.95, 1e-9));
      expect(t.energyCharge(650), closeTo(200 * 0.95 + 150 * 1.55 + 300 * 1.95, 1e-9));
      expect(t.energyCharge(700), closeTo(700 * 2.10, 1e-9));
      expect(t.energyCharge(1200), closeTo(1200 * 2.58, 1e-9));
    });

    test('current table from 2026-08-01 (≈): 0.68/0.87 | 1.00/1.73/2.18 | 2.35 (all kWh) | 2.89 (all kWh)', () {
      const t = ElectricityTariff.egyptCurrentApprox;
      expect(TariffBook.forMonth(2026, 8)!.tariff, t);
      expect(TariffBook.forMonth(2026, 10)!.verification, TariffVerification.approx);
      expect(t.energyCharge(100), closeTo(50 * 0.68 + 50 * 0.87, 1e-9));
      expect(t.energyCharge(352), closeTo(200 * 1.00 + 150 * 1.73 + 2 * 2.18, 1e-9));
      expect(t.energyCharge(651), closeTo(651 * 2.35, 1e-9));
      expect(t.energyCharge(1001), closeTo(1001 * 2.89, 1e-9));
      expect(t.validate(), isNull);
    });
  });

  group('approximate household (calibrated to the July bill)', () {
    test('model kWh for July equals the bill; other months are separate and ≈', () {
      expect(approxMonthlyKwh['2026-07'], 352);
      expect(approxMonthlyKwh.length, 12);
      expect(ApproxHousehold.monthlyKwh(2026, 7), 352);
      expect(ApproxHousehold.monthlyKwh(2026, 10), approxMonthlyKwh['2026-10']);
      expect(ApproxHousehold.monthlyKwh(2026, 11), approxMonthlyKwh['2025-11'], reason: 'same calendar month');
      // Summer (AC) above winter.
      expect(approxMonthlyKwh['2026-08']!, greaterThan(approxMonthlyKwh['2026-01']!));
    });

    test('the owner profile holds only the real bill; approximate months are not bills', () {
      expect(ownerHouseholdProfile.bills, hasLength(1));
      expect(ownerHouseholdProfile.bills.single.month, '2026-07');
      expect(ownerHouseholdProfile.residents, isNull);
      expect(ownerHouseholdProfile.provenance['residents'], kDefaultNotUserData);
      expect(kDefaultNotUserData, kApproxEn);
    });

    test('settings: household kWh ≈ model until the user enters a value; fixed charges ≈ 35.6', () async {
      SharedPreferences.setMockInitialValues({});
      final s = AppSettings(await SharedPreferences.getInstance());
      expect(s.householdProfile.bills.single.kwh, 352);
      expect(s.householdKwhIsApprox, isTrue);
      expect(s.householdKwhFor(DateTime(2026, 9)), approxMonthlyKwh['2026-09']);
      expect(s.fixedChargesEgp, 35.6);
      expect(s.fixedChargesIsApprox, isTrue);
      s.householdKwhPerMonth = 250;
      expect(s.householdKwhIsApprox, isFalse);
      expect(s.householdKwhFor(DateTime(2026, 9)), 250);
      s.householdProfile = const HouseholdProfile(serviceFeeEgp: 20);
      expect(s.fixedChargesEgp, 20);
      expect(s.fixedChargesIsApprox, isFalse);
    });
  });

  group('650 kWh cliff', () {
    const t = ElectricityTariff.egyptCurrentApprox;
    test('jump at 650: first kWh above re-prices the whole month at 2.35', () {
      final c = Cliff650.of(t, monthToDateKwh: 400, projectedKwh: 620)!;
      final at650 = 200 * 1.00 + 150 * 1.73 + 300 * 2.18;
      expect(c.jumpEgp, closeTo(651 * 2.35 - at650, 1e-9));
      expect(c.near, isTrue);
      expect(c.exceeds, isFalse);
      expect(c.headroomKwh, 250);
      expect(c.flatRateEgp, 2.35);
    });
    test('projection above 650: ≈ extra EGP vs staying in the 351–650 segment', () {
      final c = Cliff650.of(t, monthToDateKwh: 500, projectedKwh: 700)!;
      expect(c.exceeds, isTrue);
      expect(c.extraEgp, closeTo(700 * 2.35 - (200 * 1.00 + 150 * 1.73 + 300 * 2.18 + 50 * 2.18), 1e-9));
    });
    test('far below 650: no warning', () {
      expect(Cliff650.of(t, monthToDateKwh: 100, projectedKwh: 400)!.warn, isFalse);
    });
    testWidgets('card shows the ≈ impact in Arabic', (tester) async {
      final c = Cliff650.of(t, monthToDateKwh: 500, projectedKwh: 700)!;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: LanguageScope(language: AppLanguage.ar, child: Scaffold(body: Cliff650Card(cliff: c))),
      ));
      expect(find.byKey(const Key('cliff650-card')), findsOneWidget);
      expect(find.text(kApproxAr), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('cliff650-text'))).data, contains('٦٥٠'));
    });
  });

  group('one label: ≈ Approx. / تقريباً', () {
    test('estimate / default / not-measured keys share the label', () {
      for (final k in ['badge.estimate', 'badge.default', 'badge.notMeasured']) {
        expect(L10n.t(AppLanguage.en, k), kApproxEn);
        expect(L10n.t(AppLanguage.ar, k), kApproxAr);
      }
      expect(L10n.t(AppLanguage.en, 'badge.simulated'), 'SIMULATED', reason: 'SIMULATED keeps its meaning');
      expect(L10n.t(AppLanguage.en, 'badge.uncalibrated'), 'UNCALIBRATED', reason: 'UNCALIBRATED keeps its meaning');
    });
    testWidgets('legacy ESTIMATE / DEFAULT badges render as the approx label', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: LanguageScope(
          language: AppLanguage.ar,
          child: Column(children: [
            DataBadge('ESTIMATE', color: Colors.blue),
            DataBadge('DEFAULT — NOT USER DATA', color: Colors.blue),
            DataBadge('SIMULATED', color: Colors.blue),
          ]),
        ),
      ));
      expect(find.text(kApproxAr), findsNWidgets(2));
      expect(find.text('SIMULATED'), findsOneWidget);
      expect(find.text('ESTIMATE'), findsNothing);
    });
  });
}
