import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/egypt/bill_check.dart';
import 'package:smartcharge/egypt/cliff.dart';
import 'package:smartcharge/egypt/household_profile.dart';
import 'package:smartcharge/forecast/crossing_forecast.dart';
import 'package:smartcharge/l10n/l10n.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/models/tariff_versions.dart';
import 'package:smartcharge/screens/egypt/bill_check_screen.dart';
import 'package:smartcharge/screens/egypt/cliff_card.dart';
import 'package:smartcharge/screens/egypt/household_profile_screen.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/sim_event.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/state/app_settings.dart';

/// Run 4 (Egypt localization) — Phase G 1, 2, 5, 7, 8 on the app side.
void main() {
  final brief = TariffBook.run4BriefTable.tariff; // 0.68/0.87 | 1.00/1.73/2.18 | 2.35 | 2.89
  double r2(double v) => (v * 100).roundToDouble() / 100;

  group('segmented tariff (Egyptian rule) — every boundary ±1 kWh', () {
    test('protected segment ≤ 100 kWh: 0.68 then 0.87', () {
      expect(r2(brief.energyCharge(49)), r2(49 * 0.68));
      expect(r2(brief.energyCharge(50)), r2(50 * 0.68));
      expect(r2(brief.energyCharge(51)), r2(50 * 0.68 + 0.87));
      expect(r2(brief.energyCharge(99)), r2(34 + 49 * 0.87));
      expect(r2(brief.energyCharge(100)), r2(34 + 50 * 0.87));
    });
    test('101–650 kWh: progressive from 0 kWh (protected bands lost) — 200, 350, 650', () {
      expect(r2(brief.energyCharge(101)), r2(101 * 1.00));
      expect(r2(brief.energyCharge(199)), r2(199 * 1.00));
      expect(r2(brief.energyCharge(200)), 200.0);
      expect(r2(brief.energyCharge(201)), r2(200 + 1.73));
      expect(r2(brief.energyCharge(349)), r2(200 + 149 * 1.73));
      expect(r2(brief.energyCharge(350)), r2(200 + 150 * 1.73));
      expect(r2(brief.energyCharge(351)), r2(200 + 259.5 + 2.18));
      expect(r2(brief.energyCharge(649)), r2(200 + 259.5 + 299 * 2.18));
      expect(r2(brief.energyCharge(650)), r2(200 + 259.5 + 300 * 2.18));
    });
    test('651–1000 kWh: ALL consumption at 2.35; above 1000: all at 2.89', () {
      expect(r2(brief.energyCharge(651)), r2(651 * 2.35));
      expect(r2(brief.energyCharge(999)), r2(999 * 2.35));
      expect(r2(brief.energyCharge(1000)), r2(1000 * 2.35));
      expect(r2(brief.energyCharge(1001)), r2(1001 * 2.89));
    });
    test('the cliff: 650 → 651 kWh re-prices the whole month', () {
      final jump = brief.energyCharge(651) - brief.energyCharge(650);
      expect(jump, greaterThan(400)); // one kWh costs > 400 EGP
      final c = CliffAnalysis.of(brief, monthToDateKwh: 640, sessionKwh: 20);
      expect(c.crossesBoundary, isTrue);
      expect(c.boundariesCrossed, [650.0]);
      expect(c.isCliff, isTrue);
      expect(c.sessionCostEgp, closeTo(brief.bill(660) - brief.bill(640), 1e-9));
      expect(c.sessionCostEgp, greaterThan(10 * c.atCurrentRateEgp));
      expect(c.kwhToNextBoundary, 10);
    });
    test('no cliff inside a segment; top segment has no next boundary', () {
      final c = CliffAnalysis.of(brief, monthToDateKwh: 210, sessionKwh: 20);
      expect(c.crossesBoundary, isFalse);
      expect(c.cliffExtraEgp, closeTo(0, 1e-9));
      final top = CliffAnalysis.of(brief, monthToDateKwh: 1200, sessionKwh: 20);
      expect(top.nextBoundaryKwh, isNull);
    });
    test('service fee is added once per month with consumption', () {
      final calc = BillCalculator(serviceFeeEgp: 12, versionOverride: TariffBook.run4BriefTable);
      expect(calc.bill(2026, 9, 300)!.totalEgp, closeTo(200 + 100 * 1.73 + 12, 1e-9));
      expect(calc.bill(2026, 9, 0)!.totalEgp, 0);
    });
    test('coded meter: flat rate for all kWh; unknown rate → no bill', () {
      const calc = BillCalculator(meterType: MeterType.coded);
      expect(calc.bill(2026, 5, 100)!.energyEgp, closeTo(274, 1e-9)); // Apr 2026 press: 2.74
      expect(calc.bill(2026, 9, 100), isNull); // Aug 2026 table: coded rate not published
      expect(const BillCalculator(meterType: MeterType.coded, codedRateOverride: 2.5).bill(2026, 9, 100)!.energyEgp, 250);
    });
  });

  group('versioned tariff tables', () {
    // Run 7 (user decision): from Aug 2026 the brief table is the current (≈)
    // table; the earlier EgyptERA reconstruction is never auto-selected.
    test('selection by month; the conflicting EgyptERA reconstruction is never auto-selected', () {
      expect(TariffBook.forMonth(2026, 3), isNull);
      expect(TariffBook.forMonth(2026, 5)!.id, TariffBook.apr2026Press.id);
      expect(TariffBook.forMonth(2026, 7)!.id, TariffBook.apr2026Press.id);
      expect(TariffBook.forMonth(2026, 8)!.id, TariffBook.aug2026Current.id);
      expect(TariffBook.forMonth(2027, 1)!.id, TariffBook.aug2026Current.id);
      for (var m = 1; m <= 12; m++) {
        expect(TariffBook.forMonth(2026, m)?.id, isNot(TariffBook.aug2026EgyptEra.id));
      }
      expect(TariffBook.aug2026EgyptEra.verification, TariffVerification.conflicting);
      expect(TariffBook.run4BriefTable.id, TariffBook.aug2026Current.id);
      expect(TariffBook.byId('EG-RES-2026-BRIEF-UNVERIFIED')!.id, TariffBook.aug2026Current.id, reason: 'stored legacy id');
    });
    test('bills use the table valid in the billed month', () {
      const calc = BillCalculator();
      expect(calc.bill(2026, 6, 300)!.version.id, TariffBook.apr2026Press.id);
      expect(calc.bill(2026, 6, 300)!.energyEgp, closeTo(200 * 0.95 + 100 * 1.55, 1e-9));
      expect(calc.bill(2026, 9, 300)!.energyEgp, closeTo(200 * 1.00 + 100 * 1.73, 1e-9)); // Run 7: current table
    });
  });

  group('bill validation against sample bills', () {
    test('matching bills pass; a large error flags the tariff/rule UNVERIFIED', () {
      const calc = BillCalculator(serviceFeeEgp: 10);
      final good = calc.bill(2026, 9, 412)!.totalEgp;
      final rows = BillCheck.run([
        BillEntry(month: '2026-09', kwh: 412, amountEgp: good + 1.5),
        const BillEntry(month: '2026-10', kwh: 250),
      ], calc);
      expect(rows.map((r) => r.status), [BillCheckStatus.match, BillCheckStatus.noAmount]);
      expect(BillCheck.tariffUnverified(rows), isFalse);
      final bad = BillCheck.run([BillEntry(month: '2026-09', kwh: 412, amountEgp: good * 1.2)], calc);
      expect(bad.single.status, BillCheckStatus.mismatch);
      expect(bad.single.errorPct, closeTo(100 * (1 / 1.2 - 1), 0.01));
      expect(BillCheck.tariffUnverified(bad), isTrue);
    });
  });

  group('household profile', () {
    test('JSON round trip (egypt_household_profile.json format) and validation', () {
      final p = HouseholdProfile(
        meterType: MeterType.prepaid,
        bills: const [BillEntry(month: '2026-07', kwh: 412, amountEgp: 690.5)],
        meterReadings: [MeterReading(date: DateTime(2026, 10, 1), readingKwh: 15234)],
        serviceFeeEgp: 10,
        residents: 4,
        airConditioners: const [AirConditioner(hp: 1.5, inverter: false)],
        waterHeaterPresent: true,
        waterHeaterKw: 1.5,
        evBatteryKwh: 40,
        chargerSettingA: 16,
      );
      final back = HouseholdProfile.fromJsonString(p.toJsonString())!;
      expect(back.toJson(), p.toJson());
      expect(back.validate(), isEmpty);
      final bad = p.copyWith(bills: const [BillEntry(month: '2026-13', kwh: -1)], residents: 0, evBatteryKwh: 2);
      expect(bad.validate(), containsAll(['bill_month_format', 'bill_kwh_range', 'residents_range', 'battery_range']));
    });
    test('empty profile: every field labeled default / missing, nothing invented', () {
      const p = HouseholdProfile();
      expect(p.isEmpty, isTrue);
      expect(p.provenance.values.where((v) => v == 'USER'), isEmpty);
      expect(p.evBatteryKwh, isNull);
    });
    test('the repo profile parses: only the one real bill of the user, nothing invented', () {
      final f = File('../edge_ai/config/egypt_household_profile.json');
      final p = HouseholdProfile.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      // Run 7: the user entered ONE postpaid bill (July 2026); every other field stays empty.
      expect(p.bills.single.month, '2026-07');
      expect(p.bills.single.kwh, 352);
      expect(p.bills.single.amountEgp, 462.0);
      expect(p.meterType, MeterType.postpaid);
      expect(p.residents, isNull);
      expect(p.evBatteryKwh, isNull);
      expect(p.airConditioners, isEmpty);
      expect(p.city, 'Cairo');
    });
    test('month-to-date household kWh from meter readings minus EV kWh measured by the box', () {
      final r = [
        MeterReading(date: DateTime(2026, 9, 25), readingKwh: 1000),
        MeterReading(date: DateTime(2026, 10, 5), readingKwh: 1100),
        MeterReading(date: DateTime(2026, 10, 20), readingKwh: 1300),
      ];
      final m = MeterMonthToDate.compute(r, DateTime(2026, 10, 1), evKwhInPeriod: 50)!;
      expect(m.periodStartInterpolated, isTrue);
      expect(m.totalKwh, closeTo(1300 - 1060, 1e-6)); // start reading interpolated to 1060
      expect(m.householdKwh, closeTo(190, 1e-6));
      expect(MeterMonthToDate.compute(r.sublist(2), DateTime(2026, 10, 1), evKwhInPeriod: 0), isNull);
    });
  });

  group('segment-crossing forecast (port of forecast_v2)', () {
    test('golden vectors from the Python pipeline', () {
      final vecs = jsonDecode(File('test/fixtures/forecast_vectors_v2.json').readAsStringSync()) as List;
      expect(vecs, isNotEmpty);
      for (final v in vecs.cast<Map<String, dynamic>>()) {
        final daily = [for (final x in v['daily'] as List) (x as num).toDouble()];
        final y = v['year'] as int, mo = v['month'] as int;
        final f = predictCrossing(daily, DateUtils.getDaysInMonth(y, mo));
        final e = v['expected'] as Map<String, dynamic>;
        expect(f.predictedKwh, closeTo((e['predicted_kwh'] as num).toDouble(), 1e-6));
        expect(f.lowKwh, closeTo((e['low_kwh'] as num).toDouble(), 1e-6));
        for (final p in (e['p_exceed'] as Map<String, dynamic>).entries) {
          expect(f.pExceed[double.parse(p.key)], closeTo((p.value as num).toDouble(), 1e-4), reason: '${v['year']}-${v['month']} ${p.key}');
        }
      }
      expect(CrossingForecastModel.bundled.kind, 'naive', reason: 'weather model did not beat the baseline (Run 4 report)');
    });
  });

  group('Egyptian grid presets (SIMULATED)', () {
    VirtualWallbox start(SimPreset p) {
      final w = VirtualWallbox(config: p.config);
      expect(w.quickStart().ok, isTrue);
      return w;
    }

    test('summer evening sag (~205 V at the box, Run 6) with the Egypt house model: charging continues', () {
      final w = start(SimPreset.egyptSummerEvening);
      w.advanceSim(const Duration(minutes: 20));
      expect(w.state, ChargingStatus.charging);
      final v = w.snapshot.measurements.voltage!;
      expect(v, inInclusiveRange(200, 210));
      expect(w.snapshot.faults, isEmpty, reason: 'Run 6: the former 207 V limit is gone');
      expect(w.pausedByUndervoltage, isFalse);
      expect(w.snapshot.houseA, greaterThan(5), reason: 'July evening: AC load in the Egypt model');
    });

    test('brownout: undervoltage pause (< 195 V for 10 s) comes BEFORE the 190 V VA-Protector trip', () {
      final w = start(SimPreset.egyptBrownout);
      SimEvent? pause, trip;
      for (var i = 0; i < 20 * 60 && (pause == null || trip == null); i++) {
        w.advanceSim(const Duration(seconds: 1));
        pause ??= w.events.where((e) => e.kind == SimEventKind.pausedByUndervoltage).firstOrNull;
        trip ??= w.events.where((e) => e.message.contains('VA-Protector undervoltage trip')).firstOrNull;
      }
      expect(pause, isNotNull);
      expect(trip, isNotNull);
      expect(pause!.simTime.isBefore(trip!.simTime), isTrue, reason: 'pause ${pause.simTime} vs trip ${trip.simTime}');
      expect(w.contactorClosed, isFalse);
    });

    test('brownout → VA-Protector trip at 190 V cuts the supply; reconnect after 60 s; no silent resume', () {
      final w = start(SimPreset.egyptBrownout);
      w.advanceSim(const Duration(minutes: 20));
      expect(w.snapshot.gridAvailable, isFalse);
      expect(w.events.any((e) => e.message.contains('VA-Protector undervoltage trip')), isTrue);
      w.advanceSim(const Duration(minutes: 12));
      expect(w.snapshot.gridAvailable, isTrue);
      expect(w.events.any((e) => e.message.contains('VA-Protector reconnects')), isTrue);
      expect(w.state, isNot(ChargingStatus.charging), reason: 'charging does not resume automatically');
      expect(w.contactorClosed, isFalse);
    });

    test('outage 90 min → restore: session ended by grid loss, no automatic resume', () {
      final w = start(SimPreset.egyptOutage);
      w.advanceSim(const Duration(minutes: 20));
      expect(w.state, ChargingStatus.gridOff);
      w.advanceSim(const Duration(minutes: 90));
      expect(w.snapshot.gridAvailable, isTrue);
      expect(w.state, ChargingStatus.idle);
      expect(w.contactorClosed, isFalse);
      expect(w.events.where((e) => e.message.contains('does not resume automatically')), isNotEmpty);
    });

    test('surge on restore is applied for 3 s and logged; contactor stays open', () {
      final w = start(SimPreset.egyptSurgeOnRestore);
      w.advanceSim(const Duration(minutes: 30, seconds: 1));
      expect(w.events.any((e) => e.kind == SimEventKind.voltageChanged && e.message.contains('surge 265 V')), isTrue);
      expect(w.snapshot.measurements.voltage!, greaterThan(255));
      w.advanceSim(const Duration(seconds: 10));
      expect(w.snapshot.measurements.voltage!, lessThan(240));
      expect(w.contactorClosed, isFalse);
    });

    test('Egypt house model: Friday/Saturday use the weekend table', () {
      final fri = HouseProfile.egyptModel.baseCurrentA(DateTime(2026, 7, 17, 8));
      final sun = HouseProfile.egyptModel.baseCurrentA(DateTime(2026, 7, 19, 8));
      expect(fri, isNot(closeTo(sun, 1e-9)));
      expect(HouseProfile.egyptModel.baseCurrentA(DateTime(2026, 7, 15, 22)),
          greaterThan(HouseProfile.egyptModel.baseCurrentA(DateTime(2026, 1, 15, 22))), reason: 'summer AC dominance');
    });
  });

  group('Arabic / RTL', () {
    test('every English key has an Arabic translation', () {
      expect(L10n.missingArabicKeys.toList(), isEmpty);
    });

    test('Egyptian number formats', () {
      expect(LocaleFmt.egp(AppLanguage.ar, 12.5), '١٢٫٥٠ ج.م');
      expect(LocaleFmt.egp(AppLanguage.en, 12.5), 'EGP 12.50');
      expect(LocaleFmt.month(AppLanguage.ar, 2026, 7), 'يوليو ٢٠٢٦');
    });

    Future<AppSettings> settingsWith(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      return AppSettings(await SharedPreferences.getInstance());
    }

    Widget host(AppLanguage lang, Widget child) => MaterialApp(
          theme: AppTheme.dark(),
          locale: lang.locale,
          supportedLocales: supportedAppLocales,
          localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
          builder: (context, c) => LanguageScope(language: lang, child: c!),
          home: child,
        );

    testWidgets('Arabic is the default language and renders right-to-left', (tester) async {
      final s = await settingsWith({});
      expect(s.language, AppLanguage.ar);
      await tester.pumpWidget(host(s.language, HouseholdProfileScreen(settings: s)));
      await tester.pumpAndSettle();
      expect(find.text('بيانات البيت'), findsOneWidget);
      expect(Directionality.of(tester.element(find.text('بيانات البيت'))), TextDirection.rtl);
      expect(find.textContaining('تقريباً'), findsWidgets, reason: 'defaults are labeled (Run 7: تقريباً)');
    });

    testWidgets('English selectable: left-to-right', (tester) async {
      final s = await settingsWith({'language': 'en'});
      await tester.pumpWidget(host(s.language, HouseholdProfileScreen(settings: s)));
      await tester.pumpAndSettle();
      expect(find.text('Household profile'), findsOneWidget);
      expect(Directionality.of(tester.element(find.text('Household profile'))), TextDirection.ltr);
    });

    testWidgets('household profile validation blocks invalid input', (tester) async {
      final s = await settingsWith({'language': 'en'});
      await tester.pumpWidget(host(AppLanguage.en, HouseholdProfileScreen(settings: s)));
      await tester.enterText(find.byKey(const Key('hp-residents')), '0');
      await tester.scrollUntilVisible(find.byKey(const Key('hp-save')), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const Key('hp-save')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byKey(const Key('hp-errors')), -300, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('hp-errors')), findsOneWidget);
      expect(s.householdProfile.residents, isNull, reason: 'not saved');
      await tester.scrollUntilVisible(find.byKey(const Key('hp-residents')), 100, scrollable: find.byType(Scrollable).first);
      await tester.enterText(find.byKey(const Key('hp-residents')), '4');
      await tester.pump();
      await tester.scrollUntilVisible(find.byKey(const Key('hp-save')), 300, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.byKey(const Key('hp-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('hp-save')));
      await tester.pumpAndSettle();
      expect(s.householdProfile.residents, 4);
    });

    testWidgets('cliff card in Arabic: "شحنة النهاردة هتعدّي ٦٥٠ ك.و.س ..."', (tester) async {
      await tester.pumpWidget(host(
        AppLanguage.ar,
        Scaffold(body: SingleChildScrollView(child: CliffCard(tariff: brief, monthToDateKwh: 640, initialSessionKwh: 20))),
      ));
      await tester.pumpAndSettle();
      final t = tester.widget<Text>(find.byKey(const Key('cliff-warning-text'))).data!;
      expect(t, startsWith('شحنة النهاردة هتعدّي ٦٥٠ ك.و.س وتزوّد الفاتورة'));
      expect(t, contains('ج.م'));
    });

    testWidgets('bill check screen: computed vs actual, mismatch flagged', (tester) async {
      final s = await settingsWith({'language': 'en'});
      s.householdProfile = const HouseholdProfile(bills: [BillEntry(month: '2026-09', kwh: 300, amountEgp: 999)]);
      await tester.pumpWidget(host(AppLanguage.en, BillCheckScreen(settings: s)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bc-unverified')), findsOneWidget);
    });
  });

  test('tariff default follows the versioned table for the current month', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings(await SharedPreferences.getInstance());
    final now = DateTime.now();
    // Run 7: ≈ 35.6 EGP fixed charges (July 2026 bill) unless the user enters a fee.
    expect(s.tariff, TariffBook.forMonthOrEarliest(now.year, now.month).tariff.copyWith(monthlyFixedFeeEgp: 35.6));
    s.householdProfile = const HouseholdProfile(serviceFeeEgp: 7);
    expect(s.tariff.monthlyFixedFeeEgp, 7);
    expect(ElectricityTariff.egyptResidential2026.rule, TierRule.egyptBands);
  });
}
