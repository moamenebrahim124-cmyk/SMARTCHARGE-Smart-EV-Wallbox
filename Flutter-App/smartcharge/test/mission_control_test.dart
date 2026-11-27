import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/screens/mission_control/mission_widgets.dart';
import 'package:smartcharge/services/cloud/cloud_http.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/charging_insights.dart';
import 'package:smartcharge/state/mission_control.dart';
import 'package:smartcharge/widgets/vehicle/top_down_car.dart';

/// Scripted Mission Control backend.
class _FakeBackend implements CloudHttp {
  final calls = <(String, String, Map<String, dynamic>?, Duration?)>[];
  final responses = <String, (int, Map<String, dynamic>?)>{};
  bool offline = false;

  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    calls.add((method, url.path, body, timeout));
    if (offline) throw Exception('network down');
    return responses['$method ${url.path}'] ?? (200, <String, dynamic>{'ok': true});
  }
}

Map<String, dynamic> _mission(String status, {double delivered = 0, String? recommended = 'NOW'}) => <String, dynamic>{
      'id': 'ms_abcdefgh',
      'status': status,
      'spec': {'goal': 'DEPART_BY'},
      'resolved': {'targetWh': 6000, 'deadlineMs': 1792900000000, 'powerW': 2300, 'powerBasis': 'MEASURED_REAL', 'assumptions': ['A1']},
      'progress': {'deliveredWh': delivered, 'dataProvenance': 'SIMULATED'},
      'plan': {
        'label': 'SIMULATED',
        'recommended': recommended,
        'notes': ['Recommendation objective: earliest completion.'],
        'results': [
          {'strategy': 'NOW', 'feasible': true, 'startMs': 1792800000000, 'completionMs': 1792810000000, 'completionBand': {'worstCaseFeasible': true}},
          {'strategy': 'CHEAPEST', 'feasible': false, 'reason': 'NO_TIME_OF_USE_TARIFF'},
        ],
      },
      'createdBy': 'agent',
    };

Future<(MissionControlState, _FakeBackend, AppSettings)> _state({bool paired = true}) async {
  SharedPreferences.setMockInitialValues({
    if (paired) 'cloudToken': 'tok_${'x' * 40}',
    if (paired) 'cloudUrl': 'https://cloud.example',
  });
  final settings = await AppSettings.load();
  final http = _FakeBackend();
  return (MissionControlState(settings: settings, http: http), http, settings);
}

void main() {
  group('estimates never invent values', () {
    test('no vehicle data → no battery %, range or time remaining', () {
      final e = estimateCharging(sessionWh: 5000, powerW: 2300);
      expect(e.socPct, isNull);
      expect(e.rangeAddedKm, isNull);
      expect(e.remaining, isNull);
      expect(e.progress, isNull);
    });

    test('battery % from user start % + measured energy, with the default-efficiency flag', () {
      final e = estimateCharging(sessionWh: 9000, powerW: 2000, startSocPct: 30, capacityKwh: 60);
      expect(e.socPct, closeTo(30 + 9 * 0.9 / 60 * 100, 1e-9));
      expect(e.socAssumesDefaultEfficiency, isTrue);
      final r = estimateCharging(sessionWh: 9000, powerW: 2000, kmPerKwh: 6, efficiencyPct: 100);
      expect(r.rangeAddedKm, 54);
    });

    test('time remaining from a mission target (preferred) or the wallbox auto-stop', () {
      final m = estimateCharging(sessionWh: 1000, powerW: 2000, missionTargetWh: 6000, missionDeliveredWh: 2000, autoStopWh: 3000);
      expect(m.targetSource, TargetSource.mission);
      expect(m.remaining, const Duration(hours: 2));
      expect(m.progress, closeTo(1 / 3, 1e-9));
      final a = estimateCharging(sessionWh: 1000, powerW: 2000, autoStopWh: 3000);
      expect(a.targetSource, TargetSource.autoStop);
      expect(a.remaining, const Duration(hours: 1));
      expect(estimateCharging(sessionWh: 1000, powerW: null, autoStopWh: 3000).remaining, isNull, reason: 'no power → no time');
    });
  });

  group('MissionControlState', () {
    test('not paired → no network calls', () async {
      final (mc, http, _) = await _state(paired: false);
      await mc.refresh();
      await mc.ask('hello');
      expect(mc.paired, isFalse);
      expect(http.calls, isEmpty);
    });

    test('refresh parses telemetry labels, missions and proposals', () async {
      final (mc, http, _) = await _state();
      http.responses['GET /api/app/mc/overview'] = (200, {
        'ok': true,
        'telemetry': {'freshness': 'STALE', 'measurementProvenance': 'SIMULATED', 'ageMs': 40000, 'state': 'CHARGING'},
        'aiAvailable': true,
        'actionsMode': 'simulate',
        'actions': [],
      });
      http.responses['GET /api/app/missions'] = (200, {'ok': true, 'missions': [_mission('ACTIVE', delivered: 1500)]});
      http.responses['GET /api/app/actions'] = (200, {
        'ok': true,
        'actions': [
          {'id': 'ap_abcdefgh', 'action': 'STOP', 'status': 'pending', 'reason': 'target reached'},
          {'id': 'ap_ijklmnop', 'action': 'PAUSE', 'status': 'simulated', 'result': {'sent': false}},
        ],
      });
      await mc.refresh();
      expect(mc.telemetry!.freshness, 'STALE');
      expect(mc.telemetry!.provenance, 'SIMULATED');
      expect(mc.focusMission!.deliveredWh, 1500);
      expect(mc.pendingProposals.single.action, 'STOP');
      expect(mc.aiAvailable, isTrue);
    });

    test('agent call: longer timeout, history and errors shown in words, nothing claimed', () async {
      final (mc, http, _) = await _state();
      http.responses['POST /api/app/agent'] = (502, {'ok': false, 'reason': 'MODEL_TIMEOUT', 'toolCalls': []});
      await mc.ask('When will it finish?');
      final call = http.calls.firstWhere((c) => c.$2 == '/api/app/agent');
      expect(call.$4, MissionControlState.agentTimeout);
      expect(mc.chat.last.role, ChatRole.error);
      expect(mc.chat.last.text, contains('Nothing was executed'));

      http.responses['POST /api/app/agent'] = (200, {
        'ok': true,
        'reply': 'Done by 06:10 (SIMULATED).',
        'toolCalls': [{'name': 'compare_charging_strategies', 'kind': 'SIMULATE', 'ok': true}],
      });
      await mc.ask('And now?');
      expect(mc.chat.last.role, ChatRole.assistant);
      expect(mc.chat.last.toolCalls.single.kind, 'SIMULATE');
      final second = http.calls.lastWhere((c) => c.$2 == '/api/app/agent');
      expect((second.$3!['history'] as List).first['text'], 'When will it finish?');
    });

    test('agent reply keeps the backend evidence (provenance per data source)', () async {
      final (mc, http, _) = await _state();
      http.responses['POST /api/app/agent'] = (200, {
        'ok': true,
        'reply': 'Measured 2.3 kW; the twin estimates 4 h.',
        'advisoryOnly': true,
        'evidence': [
          {'source': 'WALLBOX_TELEMETRY', 'label': 'Wallbox measurements', 'provenance': 'UNVERIFIED'},
          {'source': 'DIGITAL_TWIN', 'label': 'Digital Twin simulation', 'provenance': 'SIMULATED'},
        ],
        'toolCalls': const [],
      });
      await mc.ask('How long?');
      final e = mc.chat.last;
      expect(e.role, ChatRole.assistant);
      expect(e.evidence.map((x) => x.provenance), ['UNVERIFIED', 'SIMULATED']);
      expect(e.evidence.first.source, 'WALLBOX_TELEMETRY');
    });

    test('older backend without evidence → empty list, no crash', () async {
      final (mc, http, _) = await _state();
      http.responses['POST /api/app/agent'] = (200, {'ok': true, 'reply': 'Hi', 'toolCalls': const []});
      await mc.ask('hi');
      expect(mc.chat.last.evidence, isEmpty);
    });

    test('backend unreachable → readable error, no crash', () async {
      final (mc, http, _) = await _state();
      http.offline = true;
      await mc.refresh();
      expect(mc.error, contains('unreachable'));
      expect(await mc.transition('ms_abcdefgh', 'approve'), isNotNull);
    });

    test('profile push sends only user-entered vehicle values', () async {
      final (mc, http, settings) = await _state();
      settings.vehicleCapacityKwh = 58;
      await mc.pushProfile();
      final body = http.calls.single.$3!;
      expect((body['vehicle'] as Map)['batteryCapacityKwh'], 58);
      expect((body['vehicle'] as Map).containsKey('efficiencyKmPerKwh'), isFalse);
      expect(body.containsKey('tariff'), isFalse, reason: 'no cost tracker → no invented tariff');
    });
  });

  group('widgets', () {
    Widget host(Widget child) =>
        MaterialApp(theme: AppTheme.dark(), home: Scaffold(body: SingleChildScrollView(child: SizedBox(width: 380, child: child))));

    testWidgets('mission card labels the Digital Twin as SIMULATED and only enables approval with a feasible plan', (tester) async {
      String? action;
      await tester.pumpWidget(host(MissionCard(mission: McMission(_mission('AWAITING_APPROVAL')), onAction: (a) async => action = a)));
      expect(find.text('SIMULATED'), findsOneWidget);
      expect(find.textContaining('no time-of-use tariff'), findsOneWidget);
      await tester.tap(find.text('Approve & monitor'));
      expect(action, 'approve');

      final infeasible = _mission('AWAITING_APPROVAL', recommended: null);
      await tester.pumpWidget(host(MissionCard(mission: McMission(infeasible), onAction: (_) async {})));
      final btn = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve & monitor'));
      expect(btn.onPressed, isNull);
    });

    testWidgets('chat bubble shows where the data came from (measured / uncalibrated / SIMULATED / your input)', (tester) async {
      await tester.pumpWidget(host(const ChatBubble(
        entry: ChatEntry(ChatRole.assistant, 'Answer', evidence: [
          McEvidence(source: 'WALLBOX_TELEMETRY', label: 'Wallbox measurements', provenance: 'REAL'),
          McEvidence(source: 'RECORDED_TELEMETRY', label: 'Recorded telemetry', provenance: 'UNVERIFIED'),
          McEvidence(source: 'DIGITAL_TWIN', label: 'Digital Twin simulation', provenance: 'SIMULATED'),
          McEvidence(source: 'PROFILE', label: 'Your profile', provenance: 'USER_ENTERED'),
        ]),
      )));
      expect(find.text('Data used:'), findsOneWidget);
      expect(find.text('Wallbox measurements · measured'), findsOneWidget);
      expect(find.text('Recorded telemetry · measured, uncalibrated'), findsOneWidget);
      expect(find.text('Digital Twin simulation · SIMULATED'), findsOneWidget);
      expect(find.text('Your profile · your input'), findsOneWidget);
    });

    testWidgets('proposal in simulation mode states it is not sent', (tester) async {
      await tester.pumpWidget(host(ProposalCard(
        proposal: const McProposal({'id': 'ap_abcdefgh', 'action': 'STOP', 'status': 'simulated', 'result': {'sent': false}}),
        mode: 'simulate',
      )));
      expect(find.text('Not sent — simulation mode'), findsOneWidget);
    });

    testWidgets('top-down car renders with and without a charge level', (tester) async {
      await tester.pumpWidget(host(const Column(children: [
        TopDownCar(width: 120),
        TopDownCar(width: 120, fraction: 0.4, charging: true),
      ])));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TopDownCar), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
