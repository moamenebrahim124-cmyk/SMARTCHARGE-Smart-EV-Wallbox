import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/ai/ai_answer.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/cloud/cloud_http.dart';
import 'package:smartcharge/services/wallbox_service.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/mission_control.dart';
import 'package:smartcharge/state/wallbox_controller.dart';
import 'package:smartcharge/twin/insights.dart';
import 'package:smartcharge/twin/scenario.dart';
import 'package:smartcharge/twin/scene_models.dart';
import 'package:smartcharge/twin/twin_engine.dart';
import 'package:smartcharge/twin/twin_lab.dart';
import 'package:smartcharge/widgets/twin/energy_scene.dart';

/// Wallbox fake: telemetry is pushed by the test; every command is recorded.
class _RecordingWallbox implements WallboxService {
  final commands = <String>[];
  final _link = StreamController<LinkState>.broadcast();
  final _tele = StreamController<WallboxTelemetry>.broadcast();

  void push({required ChargingStatus state, double? powerW, ContactorState contactor = ContactorState.closed, String source = 'REAL', bool? calibrated = true}) {
    _tele.add(WallboxTelemetry(
      status: WallboxStatus(
        deviceId: 'WB-001', name: 'Test', online: true, gridAvailable: true, charging: state == ChargingStatus.charging,
        contactorState: contactor, rfidState: RfidState.authenticated, backupActive: false,
        voltageSensorStatus: SensorStatus.ok, currentSensorStatus: SensorStatus.ok, firmwareVersion: '1',
        currentLimitA: 16, measurementSource: source, currentCalibrated: calibrated,
      ),
      chargingStatus: state,
      measurements: ElectricalMeasurements(timestamp: DateTime.now(), voltage: 230, current: (powerW ?? 0) / 230, power: powerW, energy: 1000),
    ));
  }

  @override
  String get transportLabel => 'Test';
  @override
  Stream<LinkState> get link => _link.stream;
  @override
  Stream<WallboxTelemetry> get telemetry => _tele.stream;
  @override
  Stream<SystemEvent> get events => const Stream.empty();
  @override
  Stream<RfidEvent> get rfidEvents => const Stream.empty();
  @override
  Future<void> connect() async => _link.add(const LinkState(LinkPhase.connected, transport: 'Test'));
  @override
  Future<void> disconnect() async {}
  Future<CommandResult> _rec(String c) async {
    commands.add(c);
    return const CommandResult.ok();
  }

  @override
  Future<CommandResult> requestAuthorization() => _rec('REQUEST_AUTHORIZATION');
  @override
  Future<CommandResult> cancelAuthorization() => _rec('CANCEL_AUTHORIZATION');
  @override
  Future<CommandResult> startCharging({String? authId}) => _rec('START');
  @override
  Future<CommandResult> stopCharging() => _rec('STOP');
  @override
  Future<CommandResult> pauseCharging() => _rec('PAUSE');
  @override
  Future<CommandResult> resumeCharging() => _rec('RESUME');
  @override
  Future<CommandResult> clearFaults() => _rec('CLEAR_FAULTS');
  @override
  Future<CommandResult> updateConfig(WallboxConfig config) => _rec('SET_CONFIG');
  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async => const [];
  @override
  Future<ChargingSession?> fetchSession(String sessionId) async => null;
  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async => const [];
  @override
  Future<void> dispose() async {}
}

class _Backend implements CloudHttp {
  final paths = <String>[];
  (int, Map<String, dynamic>?) agent = (200, {'ok': true, 'reply': 'Start now finishes earliest; power is the main uncertainty.', 'toolCalls': []});

  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    paths.add('$method ${url.path}');
    if (url.path == '/api/app/agent') return agent;
    if (url.path == '/api/app/mc/overview') return (200, {'ok': true, 'telemetry': {}, 'aiAvailable': true, 'actions': []});
    return (200, <String, dynamic>{'ok': true, 'missions': [], 'actions': []});
  }
}

const _t0 = 1792872000000; // 2026-10-24 20:00 UTC
const _ctx = ScenarioContext(nowMs: _t0, tzOffsetMin: 180, voltageV: 230, chargerLimitA: 20,
    tariff: TwinTariff.flat(1.15, currency: 'EGP', note: 'tiered'));
const _complete = ScenarioInputs(capacityKwh: 60, startSocPct: 30, targetSocPct: 80, powerSource: PowerSource.manual, manualPowerKw: 3.7);

Future<(TwinLabState, _RecordingWallbox, WallboxController, _Backend)> _lab({bool paired = true}) async {
  SharedPreferences.setMockInitialValues({'connMode': ConnectionMode.esp32.index, if (paired) 'cloudToken': 'tok_${'x' * 40}', if (paired) 'cloudUrl': 'https://cloud.example'});
  final settings = await AppSettings.load();
  final wb = WallboxController(history: MeasurementHistory(), settings: settings);
  final svc = _RecordingWallbox();
  await wb.attach(svc);
  final http = _Backend();
  final mc = MissionControlState(settings: settings, http: http);
  final lab = TwinLabState(settings: settings, wallbox: wb, missionControl: mc, clock: () => DateTime.fromMillisecondsSinceEpoch(_t0));
  return (lab, svc, wb, http);
}

String _time(double ms) => DateTime.fromMillisecondsSinceEpoch(ms.round(), isUtc: true).toIso8601String().substring(11, 16);

void main() {
  group('scenario evaluation', () {
    test('missing inputs are listed and nothing is computed', () {
      final e = evaluateScenario(const ScenarioInputs(powerSource: PowerSource.measured), _ctx);
      expect(e.ready, isFalse);
      expect(e.comparison, isNull);
      expect(e.missing, containsAll(['Battery capacity', 'Starting battery %', 'Target battery %']));
      expect(e.missing.any((m) => m.startsWith('Charging power')), isTrue, reason: 'no live measurement → no invented power');
    });

    test('contradictory battery % is rejected', () {
      final e = evaluateScenario(_complete.copyWith(targetSocPct: () => 20), _ctx);
      expect(e.ready, isFalse);
      expect(e.errors.single, contains('above the starting'));
    });

    test('complete scenario: energy, plans, tiered tariff never enables CHEAPEST, efficiency assumption stated', () {
      final e = evaluateScenario(_complete, _ctx);
      expect(e.ready, isTrue);
      expect(e.input!.targetWh, closeTo(60000 * 0.5 / 0.9, 1e-6));
      expect(e.comparison!.of(TwinStrategy.cheapest)!.reason, 'NO_TIME_OF_USE_TARIFF');
      expect(e.efficiencyAssumed, isTrue);
      expect(e.assumptions.first, contains('assumed 90'));
      // Same model as the engine: NOW == a direct simulatePlan call.
      final direct = simulatePlan(e.input!.withStrategy(TwinStrategy.now));
      expect(e.comparison!.of(TwinStrategy.now)!.completionMs, direct.completionMs);
    });

    test('physics: 3.7 kW at 230 V (16.1 A) on a 16 A wallbox is flagged as OVERCURRENT', () {
      const tight = ScenarioContext(nowMs: _t0, tzOffsetMin: 180, voltageV: 230, chargerLimitA: 16);
      final e = evaluateScenario(_complete, tight);
      expect(e.comparison!.of(TwinStrategy.now)!.feasible, isFalse);
      expect(e.comparison!.of(TwinStrategy.now)!.violations.single, contains('OVERCURRENT'));
    });

    test('sensitivity is ranked; power uncertainty dominates for a manual power', () {
      final e = evaluateScenario(_complete, _ctx);
      expect(e.sensitivities.first.factor, 'Charging power');
      expect(e.sensitivities.first.deltaMinutes, greaterThan(0));
      for (var i = 1; i < e.sensitivities.length; i++) {
        expect(e.sensitivities[i - 1].deltaMinutes!.abs(), greaterThanOrEqualTo(e.sensitivities[i].deltaMinutes!.abs()));
      }
    });

    test('a departure that is too early makes plans infeasible and the insight says why', () {
      final e = evaluateScenario(_complete.copyWith(departureMin: () => 2 * 60), _ctx); // 23:00 local → 02:00
      expect(e.comparison!.of(TwinStrategy.now)!.feasible, isFalse);
      final ins = buildInsights(e, time: _time);
      expect(ins.where((i) => i.kind == InsightKind.constraint).map((i) => i.body).join(' '), contains('Misses the target'));
      expect(ins.any((i) => i.kind == InsightKind.preferable), isFalse, reason: 'no plan is presented as preferable');
    });

    test('insights reference computed results and never claim cost savings on a tiered tariff', () {
      final e = evaluateScenario(_complete.copyWith(window: () => const TwinWindow(60, 360)), _ctx);
      final ins = buildInsights(e, time: _time);
      final pref = ins.firstWhere((i) => i.kind == InsightKind.preferable);
      final now = e.comparison!.of(TwinStrategy.now)!;
      expect(pref.title, contains(_time(now.completionMs!)));
      expect(pref.body, contains('identical across plans'));
      expect(ins.map((i) => i.body).join(' ').toLowerCase(), isNot(contains('saving')));
      expect(ins.firstWhere((i) => i.title.contains('Cheapest')).body, contains('tiered'));
    });
  });

  group('lab state', () {
    test('input changes drive the scene; scrubbing follows the plan timeline', () async {
      final (lab, _, _, _) = await _lab();
      expect(lab.evaluation.ready, isFalse);
      expect(lab.scene.flowing, isFalse);
      lab.update((_) => _complete.copyWith(window: () => const TwinWindow(60, 360)));
      lab.select(TwinStrategy.window);
      lab.scrubTo(0); // 23:00 local: before the window
      expect(lab.scene.flowing, isFalse);
      final r = lab.selectedResult!;
      final (a, b) = lab.span;
      lab.scrubTo((r.startMs! + 30 * 60000 - a) / (b - a));
      expect(lab.scene.flowing, isTrue);
      final socMid = lab.scene.socFraction!;
      expect(socMid, greaterThan(0.30));
      lab.scrubTo(1);
      expect(lab.scene.complete, isTrue);
      expect(lab.scene.socFraction, closeTo(0.80, 1e-5)); // segment energy is rounded to 0.1 Wh
      final model = labSceneModel(lab);
      expect(model.simulated, isTrue);
      expect(model.qualityLabel, 'SIMULATED');
    });

    test('baseline: pin, change, compare, reset', () async {
      final (lab, _, _, _) = await _lab();
      lab.update((_) => _complete);
      lab.pinBaseline();
      expect(lab.differsFromBaseline, isFalse);
      lab.update((s) => s.copyWith(manualPowerKw: () => 7.4));
      expect(lab.differsFromBaseline, isTrue);
      final faster = lab.evaluation.comparison!.of(TwinStrategy.now)!.completionMs!;
      final base = lab.baselineEvaluation!.comparison!.of(TwinStrategy.now)!.completionMs!;
      expect(faster, lessThan(base));
      lab.resetToBaseline();
      expect(lab.inputs, _complete);
    });

    test('live measurement is used only while CHARGING, with its real basis', () async {
      final (lab, svc, wb, _) = await _lab();
      svc.push(state: ChargingStatus.ready, powerW: 0);
      await Future<void>.delayed(Duration.zero);
      lab.refreshContext();
      expect(lab.context.measuredPowerW, isNull);
      svc.push(state: ChargingStatus.charging, powerW: 3600, calibrated: false);
      await Future<void>.delayed(Duration.zero);
      lab.refreshContext();
      expect(lab.context.measuredPowerW, 3600);
      expect(lab.context.measuredBasis, 'MEASURED_UNVERIFIED');
      svc.push(state: ChargingStatus.charging, powerW: 3600, source: 'SIMULATED');
      await Future<void>.delayed(Duration.zero);
      lab.refreshContext();
      expect(lab.context.measuredBasis, 'MEASURED_SIMULATED');
      expect(wb.isLive, isTrue);
    });

    test('simulation, AI explanation and backend validation never dispatch wallbox commands', () async {
      final (lab, svc, wb, http) = await _lab();
      final pending = <WallboxCommand?>[];
      wb.pendingCommand.addListener(() => pending.add(wb.pendingCommand.value));
      svc.push(state: ChargingStatus.charging, powerW: 3600);
      await Future<void>.delayed(Duration.zero);
      lab.update((_) => _complete);
      for (final s in TwinStrategy.values) {
        lab.select(s);
      }
      for (var i = 0; i <= 10; i++) {
        lab.scrubTo(i / 10);
      }
      lab.pinBaseline();
      await lab.explain(time: _time);
      await lab.validateOnBackend();
      expect(svc.commands, isEmpty);
      expect(pending, isEmpty);
      expect(http.paths.where((x) => x.contains('/api/app/command') || x.contains('/actions/decide')), isEmpty);
      expect(http.paths, contains('POST /api/app/missions'));
    });

    // Demo Mode (2026-11-18): never "not configured" — the Offline AI explains
    // when Gemini cannot; Gemini text is shown only when it really answered.
    test('AI: not paired / empty / failed Gemini replies fall back to the Offline AI; a real reply is badged Gemini', () async {
      final (unpaired, _, _, _) = await _lab(paired: false);
      unpaired.update((_) => _complete);
      await unpaired.explain(time: _time);
      expect(unpaired.aiStatus, AiStatus.done);
      expect(unpaired.aiSource, AiSource.offline);
      expect(unpaired.aiText, contains('1) '), reason: 'step-by-step offline explanation (app language)');
      expect(unpaired.ai.lastFallbackReason, 'NOT_PAIRED');

      final (lab, _, _, http) = await _lab();
      lab.update((_) => _complete);
      http.agent = (200, {'ok': true, 'reply': '   ', 'toolCalls': []});
      await lab.explain(time: _time);
      expect(lab.aiSource, AiSource.offline, reason: 'an empty Gemini reply is never shown');
      http.agent = (502, {'ok': false, 'reason': 'MODEL_INVALID_OUTPUT'});
      await lab.explain(time: _time);
      expect(lab.aiSource, AiSource.offline);
      expect(lab.aiText, isNot(contains('MODEL_INVALID_OUTPUT')));
      http.agent = (502, {'ok': false, 'reason': 'AI_UNAVAILABLE'});
      await lab.explain(time: _time);
      expect(lab.aiSource, AiSource.offline);
      expect(lab.ai.lastFallbackReason, 'NOT_CONFIGURED');
      http.agent = (200, {'ok': true, 'reply': 'Start now is earliest.', 'toolCalls': []});
      await lab.explain(time: _time);
      expect(lab.aiStatus, AiStatus.done);
      expect(lab.aiSource, AiSource.gemini);
      expect(lab.aiText, 'Start now is earliest.');
      expect(lab.evaluation.ready, isTrue, reason: 'deterministic results unaffected');
    });

    test('the explanation prompt carries computed numbers and forbids actions', () async {
      final (lab, _, _, _) = await _lab();
      lab.update((_) => _complete);
      final prompt = lab.explanationPrompt(time: _time);
      expect(prompt, contains('COMPUTED'));
      expect(prompt, contains('do not request any actions'));
      expect(prompt, contains('Tariff: none'), reason: 'no tariff in this setup → stated, not invented');
      expect(prompt, contains('3.70 kW (USER)'));
    });
  });

  group('live scene', () {
    test('energy flows only with live CHARGING, closed contactor and real power', () async {
      final (_, svc, wb, _) = await _lab();
      svc.push(state: ChargingStatus.charging, powerW: 3600);
      await Future<void>.delayed(Duration.zero);
      expect(liveEnergyFlowing(wb), isTrue);
      svc.push(state: ChargingStatus.charging, powerW: 3600, contactor: ContactorState.open);
      await Future<void>.delayed(Duration.zero);
      expect(liveEnergyFlowing(wb), isFalse);
      svc.push(state: ChargingStatus.paused, powerW: 0, contactor: ContactorState.open);
      await Future<void>.delayed(Duration.zero);
      expect(liveEnergyFlowing(wb), isFalse);
      final m = liveSceneModel(wb, ConnectionMode.esp32);
      expect(m.vehicleLabel, 'Battery % unknown');
      expect(m.qualityLabel, 'LIVE');
    });

    test('offline: no flow, OFFLINE quality, unknown grid', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await AppSettings.load();
      final wb = WallboxController(history: MeasurementHistory(), settings: settings);
      final m = liveSceneModel(wb, ConnectionMode.esp32);
      expect(m.flowing, isFalse);
      expect(m.qualityLabel, 'OFFLINE');
      expect(m.gridOk, isNull);
      expect(m.health, WallboxHealth.offline);
    });

    testWidgets('scene renders, reports taps, and does not animate under reduced motion', (tester) async {
      SceneComponent? tapped;
      const model = SceneModel(
        flowing: true, simulated: true, health: WallboxHealth.charging, gridOk: true, socFraction: 0.5,
        gridLabel: 'Online', wallboxLabel: 'Charging (sim.)', vehicleLabel: 'Sim. 50 %', flowLabel: '3.70 kW sim.', qualityLabel: 'SIMULATED',
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(390, 844), disableAnimations: true),
          child: Scaffold(body: SizedBox(width: 360, child: EnergyScene(model: model, onTap: (c) => tapped = c))),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.text('SIMULATION'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Wallbox: Charging (sim.)'));
      expect(tapped, SceneComponent.wallbox);
      expect(tester.takeException(), isNull);
    });
  });
}
