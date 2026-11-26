import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/di/app_scope.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/screens/cost/cost_screen.dart';
import 'package:smartcharge/screens/settings/tariff_screen.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/cost_tracker.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/wallbox_controller.dart';

ChargingSession _session(String id, double wh) => ChargingSession(
      sessionId: id,
      startTime: DateTime(2026, 10, 15, 10),
      energyWh: wh,
      averagePowerW: 7000,
      peakPowerW: 7400,
      authenticationMethod: AuthenticationMethod.rfid,
      finalStatus: SessionFinalStatus.active,
    );

void main() {
  late AppSettings settings;
  late WallboxController wallbox;
  late CostTracker cost;
  late List<AppAlert> alerts;
  var now = DateTime(2026, 10, 15, 12);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    now = DateTime(2026, 10, 15, 12);
    settings = await AppSettings.load();
    settings.connectionMode = ConnectionMode.esp32;
    // Run 7: without a user value the household is ≈ the calibrated model; these
    // tests isolate the EV mechanics, so the household is set to 0 kWh.
    settings.householdKwhPerMonth = 0;
    wallbox = WallboxController(history: MeasurementHistory(), settings: settings);
    cost = CostTracker(settings: settings, wallbox: wallbox, prefs: await SharedPreferences.getInstance(), clock: () => now)
      ..start();
    alerts = [];
    cost.alerts.listen(alerts.add);
  });

  tearDown(() {
    cost.dispose();
    wallbox.dispose();
  });

  test('EV energy from the live session drives consumption, price and cost', () async {
    wallbox.activeSession.value = _session('S-1', 60000); // 60 kWh
    await Future<void>.delayed(Duration.zero);
    final s = cost.snapshot;
    expect(s.evKwh, closeTo(60, 1e-9));
    expect(s.bracketIndex, 1);
    // Run 7: current table from Aug 2026 (≈) + ≈ 35.6 EGP fixed charges.
    expect(s.ratePerKwh, 0.87);
    expect(s.billSoFarEgp, closeTo(50 * 0.68 + 10 * 0.87 + 35.6, 1e-9));
    expect(s.nextThresholdKwh, 100);
    expect(s.remainingKwh, closeTo(40, 1e-9));
    expect(s.nextRatePerKwh, 1.00);
    expect(s.crossingCostEgp, closeTo(101 * 1.00 - (50 * 0.68 + 50 * 0.87), 1e-9));
    expect(s.sessionCostEgp, closeTo(50 * 0.68 + 10 * 0.87, 1e-9));
  });

  test('approach and enter alerts fire once each, with next tariff, remaining kWh and impact', () async {
    wallbox.activeSession.value = _session('S-1', 45000); // 5 kWh below 50
    await Future<void>.delayed(Duration.zero);
    expect(alerts, hasLength(1));
    expect(alerts.single.kind, AlertKind.tariff);
    expect(alerts.single.title, contains('51–100'));
    expect(alerts.single.message, contains('5.0 kWh left'));
    expect(alerts.single.message, contains('0.87 EGP/kWh'));
    expect(alerts.single.message, contains('adds'));

    wallbox.activeSession.value = _session('S-1', 46000); // still approaching: no repeat
    await Future<void>.delayed(Duration.zero);
    expect(alerts, hasLength(1));

    wallbox.activeSession.value = _session('S-1', 60000); // entered bracket 2
    await Future<void>.delayed(Duration.zero);
    expect(alerts, hasLength(2));
    expect(alerts.last.title, contains('Higher tariff bracket'));
    expect(alerts.last.message, contains('0.87 EGP/kWh'));

    wallbox.activeSession.value = _session('S-1', 61000);
    await Future<void>.delayed(Duration.zero);
    expect(alerts, hasLength(2));
  });

  test('alerts respect the notification switch', () async {
    settings.setAlert(AlertKind.tariff, false);
    wallbox.activeSession.value = _session('S-1', 48000);
    await Future<void>.delayed(Duration.zero);
    expect(alerts, isEmpty);
  });

  test('household estimate is prorated so far and used in full for the projection', () async {
    settings.householdKwhPerMonth = 310; // 10 kWh/day in a 31-day October
    await Future<void>.delayed(Duration.zero);
    final s = cost.snapshot;
    expect(s.householdKwh, closeTo(310 * 14.5 / 31, 1e-6));
    expect(s.projectedKwh, closeTo(310, 1e-6));
    expect(s.projectedBillEgp, closeTo(200 * 1.00 + 110 * 1.73 + 35.6, 1e-6));
    expect(s.bracketIndex, 2); // 145 kWh so far
  });

  test('projected crossing reports the extra cost', () async {
    settings.householdKwhPerMonth = 300;
    wallbox.activeSession.value = _session('S-1', 100000); // 100 kWh EV by mid-month
    await Future<void>.delayed(Duration.zero);
    final s = cost.snapshot;
    expect(s.projectedKwh, greaterThan(s.nextThresholdKwh!));
    expect(s.projectedImpactEgp, greaterThan(0));
  });

  testWidgets('cost dashboard renders live price, totals, projection and the ladder', (tester) async {
    final services = await AppServices.bootstrap();
    await tester.pumpWidget(AppScope(
      services: services,
      child: MaterialApp(theme: AppTheme.dark(), home: const Scaffold(body: CostScreen())),
    ));
    await tester.pump();
    expect(find.text('Electricity cost'), findsOneWidget);
    expect(find.text('PRICE NOW'), findsOneWidget);
    expect(find.text('TOTAL COST'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('ESTIMATED BILL'), 200);
    expect(find.text('ESTIMATED BILL'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('2.89'), 300); // Run 7: top rate of the current table
    expect(find.text('2.89'), findsOneWidget);
    services.cost.dispose();
    services.wallbox.dispose();
  });

  testWidgets('tariff editor saves household use and rejects invalid brackets', (tester) async {
    final services = await AppServices.bootstrap();
    await tester.pumpWidget(AppScope(
      services: services,
      child: MaterialApp(theme: AppTheme.dark(), home: const TariffScreen()),
    ));
    await tester.enterText(find.byKey(const Key('limit3')), '150'); // below 200 → invalid
    await tester.tap(find.text('SAVE'));
    await tester.pump();
    await tester.scrollUntilVisible(find.textContaining('Bracket 4'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Bracket 4'), findsOneWidget);
    expect(services.settings.tariffIsDefault, isTrue);

    await tester.enterText(find.byKey(const Key('limit3')), '350');
    await tester.enterText(find.byKey(const Key('household')), '250');
    await tester.tap(find.text('SAVE'));
    await tester.pump();
    expect(services.settings.householdKwhPerMonth, 250);
    expect(services.settings.tariffIsDefault, isTrue); // unchanged brackets keep the verified default
    services.cost.dispose();
    services.wallbox.dispose();
  });
}
