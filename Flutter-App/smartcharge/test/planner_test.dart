import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/di/app_scope.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/screens/twin/planner_view.dart';
import 'package:smartcharge/services/cloud/cloud_http.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/planner.dart';
import 'package:smartcharge/state/wallbox_controller.dart';
import 'package:smartcharge/twin/scenario.dart';
import 'package:smartcharge/twin/twin_lab.dart';

const _t0 = 1792872000000; // 23:00 local at +03:00

/// Deterministic planner response (shape of cloud/lib/planner_service.js).
Map<String, dynamic> planResponse({bool feasible = true}) => {
      'ok': true,
      'simulationOnly': true,
      'goal': {'language': 'en', 'intent': 'plan', 'targetSocPct': 80, 'currentSocPct': 35, 'batteryCapacityKwh': 60, 'departureAtMs': _t0 + 8 * 3600000, 'asked': ['departure']},
      'inputs': {
        'targetSocPct': {'value': 80, 'source': 'USER'},
        'currentSocPct': {'value': 35, 'source': 'USER'},
        'batteryCapacityKwh': {'value': 60, 'source': 'USER'},
        'chargingPowerKw': {'value': 2.3, 'source': 'MEASURED', 'quality': 'LIVE', 'basis': 'MEASURED_REAL'},
        'efficiencyPct': {'value': 90, 'source': 'ASSUMED'},
        'departure': {'value': _t0 + 8 * 3600000, 'source': 'USER', 'label': 'tomorrow 07:00'},
        'tariff': {'source': 'MISSING'},
      },
      'notes': ['The wallbox has no data link to the car: battery % values are what you entered.'],
      'questions': [],
      'invalid': [],
      'plan': {
        'label': 'SIMULATED',
        'target': {'socPct': 80, 'energyAtWallWh': 30000, 'batteryEnergyKwh': 27},
        'deadlineMs': _t0 + 8 * 3600000,
        'targetFeasible': feasible,
        'maxReachableSocPct': feasible ? null : 62,
        'recommendedId': feasible ? 'NOW' : null,
        'objective': feasible ? 'Earliest completion.' : 'No plan reaches the target before departure — see alternatives.',
        'tariffNote': 'No tariff configured: cost is not estimated.',
        'assumptions': ['Charging efficiency 90 % (assumed).'],
        'alternatives': feasible ? [] : [{'kind': 'REDUCE_TARGET', 'targetSocPct': 62}],
        'scenarios': [
          {'id': 'NOW', 'feasible': feasible, 'reason': feasible ? null : 'TARGET_NOT_REACHED_BEFORE_DEADLINE', 'startMs': _t0, 'completionMs': feasible ? _t0 + 4 * 3600000 : null,
            'chargingMinutes': 480, 'energyWh': 30000, 'estimatedCost': 11.5, 'currency': 'EGP', 'targetSocPct': 80, 'violations': [], 'warnings': [], 'assumptions': [], 'worstCaseFeasible': true},
          if (!feasible)
            {'id': 'REDUCED_TARGET', 'feasible': true, 'startMs': _t0, 'completionMs': _t0 + 7 * 3600000, 'chargingMinutes': 420, 'energyWh': 18000,
              'estimatedCost': null, 'targetSocPct': 62, 'violations': [], 'warnings': [], 'assumptions': [], 'worstCaseFeasible': true},
        ],
      },
      'explanation': {'text': 'Simulated plan: reaching 80 % needs about 30 kWh.', 'source': 'COMPUTED'},
      'ai': {'status': 'ok', 'code': null},
      'telemetry': {'freshness': 'LIVE', 'provenance': 'REAL'},
    };

class _Backend implements CloudHttp {
  final calls = <(String, Map<String, dynamic>?)>[];
  final responses = <String, (int, Map<String, dynamic>?)>{};

  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    calls.add((url.path, body));
    return responses[url.path] ?? (200, <String, dynamic>{'ok': true, 'telemetry': {}, 'missions': [], 'actions': []});
  }
}

Future<(PlannerState, _Backend)> _planner({bool paired = true}) async {
  SharedPreferences.setMockInitialValues({if (paired) 'cloudToken': 'tok_${'x' * 40}', if (paired) 'cloudUrl': 'https://cloud.example'});
  final settings = await AppSettings.load();
  final http = _Backend();
  return (PlannerState(settings: settings, http: http), http);
}

void main() {
  group('PlannerState', () {
    // Demo Mode (2026-11-18): no dead end when not paired — the goal is
    // parsed and planned on the phone (Offline AI, validated locally).
    test('not paired: no network call, the goal is planned on the phone (validated locally)', () async {
      final (pl, http) = await _planner(paired: false);
      await pl.send('80% by 7');
      expect(http.calls, isEmpty);
      expect(pl.offline, isTrue);
      expect(pl.turns.last.kind, TurnKind.questions, reason: 'missing inputs are asked, not an error');
      expect(pl.turns.where((t) => t.kind == TurnKind.error), isEmpty);
      await pl.send('عايز العربية من 30% ل 80% بطارية 40 كيلوواط ساعة جاهزة الساعة 7 الصبح');
      expect(http.calls, isEmpty);
      expect(pl.plan, isNotNull);
      expect(pl.explanationSource, 'OFFLINE_AI');
      expect(pl.explanation, contains('1)'));
      final s = pl.plan!.scenario('NOW')!;
      expect(s.energyWh! / 1000, closeTo(40 * 0.5 / 0.9, 0.01), reason: 'numbers come from the twin');
      expect(pl.runPlanFor(), isNotNull);
    });

    test('questions: the goal round-trips and the pending question is sent with the next message', () async {
      final (pl, http) = await _planner();
      http.responses['/api/app/planner'] = (200, {
        'ok': true, 'goal': {'language': 'en', 'targetSocPct': 80, 'asked': ['currentSocPct']},
        'inputs': {'currentSocPct': {'source': 'MISSING'}}, 'questions': [{'field': 'currentSocPct', 'question': 'What is the current battery percentage?'}],
        'invalid': [], 'plan': null, 'ai': {'status': 'ok'}, 'telemetry': {},
      });
      await pl.send('I want 80% before 7 AM');
      expect(pl.questions.single.field, 'currentSocPct');
      expect(pl.plan, isNull);
      await pl.send('35%');
      final body = http.calls.last.$2!;
      expect(body['goal'], {'language': 'en', 'targetSocPct': 80, 'asked': ['currentSocPct']});
      expect(body['pendingQuestion'], 'What is the current battery percentage?');
      expect(body['message'], '35%');
    });

    test('numbers are displayed exactly as the backend twin computed them', () async {
      final (pl, _) = await _planner();
      pl.applyResponse(planResponse());
      expect(pl.plan!.scenarios.single.cost, 11.5);
      expect(pl.plan!.energyAtWallWh, 30000);
      expect(pl.selectedId, 'NOW');
      expect(pl.inputs['efficiencyPct']!.source, 'ASSUMED');
      expect(pl.inputs['chargingPowerKw']!.quality, 'LIVE');
    });

    test('approval: explicit, sends goal + scenario only to the planner endpoint, never a command', () async {
      final (pl, http) = await _planner();
      pl.applyResponse(planResponse(feasible: false));
      expect(pl.selectedId, 'REDUCED_TARGET', reason: 'the feasible alternative is preselected');
      pl.select('NOW');
      expect(await pl.approve(), isFalse, reason: 'infeasible scenarios are never sent');
      expect(http.calls, isEmpty);
      pl.select('REDUCED_TARGET');
      http.responses['/api/app/planner/approve'] = (200, {'ok': true, 'approved': true, 'mission': {'id': 'ms_x', 'status': 'ACTIVE'}, 'note': 'Nothing was sent to the wallbox.'});
      expect(await pl.approve(), isTrue);
      final approve = http.calls.firstWhere((c) => c.$1 == '/api/app/planner/approve').$2!;
      expect(approve['scenarioId'], 'REDUCED_TARGET');
      expect(approve.containsKey('goal'), isTrue);
      expect(pl.approvalMessage, contains('Nothing was sent'));
      expect(http.calls.map((c) => c.$1).where((p) => p.contains('/command') || p.contains('/actions/decide')), isEmpty);
    });

    test('AI unavailable / unreachable server: the Offline AI plans on the phone; manual edits still use the backend', () async {
      final (pl, http) = await _planner();
      http.responses['/api/app/planner'] = (200, {'ok': true, 'goal': {}, 'inputs': {}, 'questions': [], 'invalid': [], 'plan': null,
        'ai': {'status': 'unavailable', 'code': 'AI_UNAVAILABLE'}, 'telemetry': {}});
      await pl.send('from 30% to 80%, 40 kWh battery, ready by 7 am');
      expect(pl.offline, isTrue);
      expect(pl.plan, isNotNull);
      expect(pl.explanationSource, 'OFFLINE_AI');
      expect(pl.turns.where((t) => t.kind == TurnKind.error), isEmpty, reason: 'never a dead end');
      http.responses['/api/app/planner'] = (0, null); // network down
      await pl.send('from 20% to 90%, 40 kWh battery');
      expect(pl.offline, isTrue);
      expect(pl.plan!.targetSocPct, 90);
      http.responses['/api/app/planner'] = (200, planResponse());
      await pl.patch({'currentSocPct': 35}, echo: '35 %');
      expect(http.calls.last.$2!['patch'], {'currentSocPct': 35});
      expect(http.calls.last.$2!.containsKey('message'), isFalse, reason: 'manual edits never go through the AI');
      expect(pl.offline, isFalse, reason: 'the backend answered again');
    });

    test('Open in Lab copies the goal into the existing Lab (regression: Lab still computes)', () async {
      final (pl, _) = await _planner();
      final settings = pl.settings;
      final wb = WallboxController(history: MeasurementHistory(), settings: settings);
      final lab = TwinLabState(settings: settings, wallbox: wb, clock: () => DateTime.fromMillisecondsSinceEpoch(_t0));
      pl.applyResponse({...planResponse(), 'goal': {...planResponse()['goal'] as Map<String, dynamic>, 'chargingPowerKw': 3.7}});
      pl.openInLab(lab);
      expect(lab.inputs.capacityKwh, 60);
      expect(lab.inputs.startSocPct, 35);
      expect(lab.inputs.targetSocPct, 80);
      expect(lab.inputs.powerSource, PowerSource.manual);
      expect(lab.inputs.manualPowerKw, 3.7);
      expect(lab.inputs.efficiencyPct, isNull, reason: 'an assumed efficiency stays an assumption');
      expect(lab.evaluation.ready, isTrue);
    });
  });

  testWidgets('Planner view: simulation label, source badges, scenarios and approval gating', (tester) async {
    SharedPreferences.setMockInitialValues({'cloudToken': 'tok_${'x' * 40}', 'cloudUrl': 'https://cloud.example'});
    final services = await AppServices.bootstrap();
    await tester.pumpWidget(AppScope(
      services: services,
      child: MaterialApp(theme: AppTheme.dark(), home: const Scaffold(body: PlannerView())),
    ));
    expect(find.text('SIMULATION ONLY'), findsOneWidget);
    services.planner.applyResponse(planResponse(feasible: false));
    await tester.pumpAndSettle();
    expect(find.text('YOUR INPUT'), findsWidgets);
    expect(find.text('LIVE'), findsOneWidget);
    expect(find.text('ASSUMED'), findsOneWidget);
    expect(find.text('COMPUTED SUMMARY'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Reduced target'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('NOT FEASIBLE'), findsOneWidget);
    expect(find.textContaining('Lower the target to 62 %'), findsOneWidget);
    services.planner.select('NOW');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Not feasible'), 200, scrollable: find.byType(Scrollable).first);
    final btn = tester.widget<FilledButton>(find.ancestor(of: find.text('Not feasible'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
    expect(btn.onPressed, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    services.cost.dispose();
    services.missionControl.dispose();
  });

  testWidgets('Planner view fits a 360 px phone (Arabic text, infeasible plan) without overflow', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'cloudToken': 'tok_${'x' * 40}', 'cloudUrl': 'https://cloud.example'});
    final services = await AppServices.bootstrap();
    await tester.pumpWidget(AppScope(
      services: services,
      child: MaterialApp(theme: AppTheme.dark(), home: const Scaffold(body: PlannerView())),
    ));
    final r = planResponse(feasible: false);
    services.planner.applyResponse({...r, 'explanation': {'text': 'لا يمكن الوصول إلى 80% قبل موعد المغادرة وفق المحاكاة.', 'source': 'AI'}});
    await tester.pumpAndSettle();
    for (var i = 0; i < 8; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    services.cost.dispose();
    services.missionControl.dispose();
  });
}
