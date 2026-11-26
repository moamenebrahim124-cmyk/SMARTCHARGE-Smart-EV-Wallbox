// Run 2 — assistant UI: entry from the Simulator, banner, RTL, plan cards with
// badges, confirmation screen (VIRTUAL EXECUTION ONLY), explicit approve
// button, fallback notice + manual form. Model calls are mocked.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/intent_source.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/screens/assistant/assistant_screen.dart';
import 'package:smartcharge/screens/simulator/simulation_banner.dart';
import 'package:smartcharge/screens/simulator/simulator_screen.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

final t0 = DateTime(2026, 10, 26, 21);

(int, Map<String, dynamic>?) _ok(String intent, String lang, Map<String, dynamic> slots) => (200, {
      'ok': true,
      'simulationOnly': true,
      'intent': {'intent': intent, 'language': lang, 'slots': slots},
      'invalid': const [],
      'unverified': const [],
      'ai': {'provider': 'gemini', 'model': 'mock', 'status': 'ok'},
    });

AssistantController _controller(VirtualWallboxService sim, List<(int, Map<String, dynamic>?)> script) {
  var i = 0;
  return AssistantController(
    intents: CloudIntentSource(paired: () => true, post: (_) async => script[i++]),
    simulator: () => sim,
    clock: () => t0,
    contextFor: (now) => planContextFor(sim.config, now: now, currentChargerSettingA: 16, tariff: ElectricityTariff.egyptResidential2026),
  );
}

void _bigView(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(1080, 12000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('chat entry from the Simulator screen', (tester) async {
    _bigView(tester);
    final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
    final c = _controller(sim, const []);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Builder(
        builder: (context) => SimulatorScreen(
          control: sim,
          onOpenAssistant: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AssistantScreen(controller: c))),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('sim-open-assistant')));
    await tester.pumpAndSettle();
    expect(find.text('Charging assistant'), findsOneWidget);
    expect(find.text(SimulationModeBanner.text), findsOneWidget, reason: 'the persistent banner stays');
    await sim.dispose();
  });

  testWidgets('plan → cards with SIMULATED/ESTIMATE → confirmation (VIRTUAL EXECUTION ONLY) → approve button runs the Simulator',
      (tester) async {
    _bigView(tester);
    final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
    final c = _controller(sim, [
      _ok('set_goal', 'en', {'currentSocPct': 40, 'targetSocPct': 80, 'batteryCapacityKwh': 60, 'deadlineTime': '07:00', 'deadlineDay': 'tomorrow'}),
    ]);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: AssistantScreen(controller: c)));
    expect(find.text(SimulationModeBanner.text), findsOneWidget);

    await tester.enterText(find.byKey(const Key('assistant-input')), '40 to 80 %, 60 kWh, by 7 AM tomorrow');
    await tester.tap(find.byKey(const Key('assistant-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('plan-card-NOW')), findsOneWidget);
    expect(find.text('SIMULATED'), findsWidgets);
    expect(find.text('≈ Approx.'), findsWidgets); // Run 7 label (was ESTIMATE)
    expect(find.text('16 A'), findsWidgets);
    expect(find.text('26.7 kWh'), findsOneWidget);

    // Chat "yes" does nothing.
    await tester.enterText(find.byKey(const Key('assistant-input')), 'yes');
    await tester.tap(find.byKey(const Key('assistant-send')));
    await tester.pumpAndSettle();
    expect(c.executions, 0);
    expect(sim.summary(), isNull);

    await tester.tap(find.byKey(const Key('plan-review-NOW')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('virtual-only-label')), findsOneWidget);
    expect(find.text('VIRTUAL EXECUTION ONLY'), findsOneWidget);
    expect(find.textContaining('Set the portable charger to 16 A'), findsOneWidget);
    expect(find.textContaining('Charger efficiency grid → battery 90 %'), findsOneWidget);
    expect(find.text(SimulationModeBanner.text), findsOneWidget);
    expect(c.executions, 0, reason: 'opening the confirmation is not approval');

    await tester.tap(find.byKey(const Key('assistant-approve')));
    await tester.pumpAndSettle();
    expect(c.executions, 1);
    expect(sim.snapshot.state, ChargingStatus.charging);
    expect(find.byKey(const Key('assistant-exec-state')), findsOneWidget);
    expect(find.byKey(const Key('twin-sim-comparison')), findsOneWidget, reason: 'live progress vs the Twin');
    await sim.dispose();
  });

  testWidgets('Arabic turns render right-to-left', (tester) async {
    _bigView(tester);
    final sim = VirtualWallboxService();
    final c = _controller(sim, [_ok('set_goal', 'ar', {'targetSocPct': 80, 'deadlineTime': '07:00'})]);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: AssistantScreen(controller: c)));
    await tester.enterText(find.byKey(const Key('assistant-input')), 'عايز العربية تبقى 80% قبل 7 الصبح');
    await tester.tap(find.byKey(const Key('assistant-send')));
    await tester.pumpAndSettle();
    final q = find.textContaining('ما نسبة شحن البطارية الآن');
    expect(q, findsOneWidget);
    expect(Directionality.of(tester.element(q)), TextDirection.rtl);
    final user = find.text('عايز العربية تبقى 80% قبل 7 الصبح');
    expect(Directionality.of(tester.element(user)), TextDirection.rtl);
    await sim.dispose();
  });

  testWidgets('Gemini unavailable → notice + manual form computes the same plan', (tester) async {
    _bigView(tester);
    final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
    final c = _controller(sim, [(503, {'ok': false, 'reason': 'AI_UNAVAILABLE'})]);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: AssistantScreen(controller: c)));
    await tester.enterText(find.byKey(const Key('assistant-input')), 'charge to 80%');
    await tester.tap(find.byKey(const Key('assistant-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('assistant-ai-notice')), findsOneWidget);
    expect(find.textContaining('not configured on the server'), findsWidgets);

    await tester.tap(find.byKey(const Key('assistant-open-form')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('form-current')), '40');
    await tester.enterText(find.byKey(const Key('form-target')), '120');
    await tester.enterText(find.byKey(const Key('form-capacity')), '60');
    await tester.tap(find.text('No deadline'));
    await tester.tap(find.byKey(const Key('form-submit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('target SoC must be between 0 and 100'), findsOneWidget, reason: 'same validation as chat');
    await tester.enterText(find.byKey(const Key('form-target')), '80');
    await tester.tap(find.byKey(const Key('form-submit')));
    await tester.pumpAndSettle();
    expect(c.result!.requiredAcWh, closeTo(26666.67, 0.01));
    expect(find.byKey(const Key('plan-card-NOW')), findsOneWidget);
    await sim.dispose();
  });
}
