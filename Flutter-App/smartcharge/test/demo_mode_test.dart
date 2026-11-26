// Demo Mode (2026-11-18): Offline AI, Gemini fallback, source badges, Twin
// scene animation mapping, reduce-motion, offline missions, guided tour and
// isolation of every new feature from the real ESP32 command path.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/ai/ai_answer.dart';
import 'package:smartcharge/ai/offline_ai.dart';
import 'package:smartcharge/ai/smartcharge_ai.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/local_intent_source.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/demo/demo_tour.dart';
import 'package:smartcharge/edge_ai/anomaly_status.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/state/local_missions.dart';
import 'package:smartcharge/state/local_planner.dart';
import 'package:smartcharge/twin/run_visuals.dart';
import 'package:smartcharge/twin/scenario.dart';
import 'package:smartcharge/twin/twin_run.dart';
import 'package:smartcharge/widgets/ai/ai_widgets.dart';
import 'package:smartcharge/widgets/twin/run_scene.dart';

import 'sim_isolation_test.dart' as iso;

const ai = OfflineSmartChargeAi();
const facts = AiFacts(monthToDateKwh: 600, voltageV: 230, chargerSettingA: 16, capacityKwh: 40, startSocPct: 50, targetSocPct: 80);

String _time(double ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms.round());
  return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

Future<void> _until(bool Function() cond, {Duration max = const Duration(seconds: 3)}) async {
  final end = DateTime.now().add(max);
  while (!cond() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('Offline AI — intents (Arabic + English)', () {
    final cases = <String, AiTopic>{
      'What is the 650 kWh cliff?': AiTopic.cliff,
      'إيه هي شريحة 650؟': AiTopic.cliff,
      'What if I charge at 20 A?': AiTopic.whatIf,
      'لو شحنت على 20 أمبير؟': AiTopic.whatIf,
      'What is the cheapest way to charge?': AiTopic.cheapest,
      'ايه ارخص وقت للشحن؟': AiTopic.cheapest,
      'fastest option please': AiTopic.fastest,
      'عايز اسرع حاجة': AiTopic.fastest,
      'How much will it cost?': AiTopic.cost,
      'هيكلفني كام؟': AiTopic.cost,
      'Show me the tariff': AiTopic.tariff,
      'Why did charging stop with a fault?': AiTopic.fault,
      'ليه حصل عطل؟': AiTopic.fault,
      'What does the Edge AI alert mean?': AiTopic.edgeAi,
      'يعني ايه التنبيه ده؟': AiTopic.edgeAi,
      'Is the voltage sensor ok?': AiTopic.sensor,
      'Can you start charging without a card?': AiTopic.capability,
      'تقدر تشغل الشحن من غير كارت؟': AiTopic.capability,
      'What can the system not do?': AiTopic.cannotDo,
      'إيه اللي النظام مايقدرش يعمله؟': AiTopic.cannotDo,
      'hello': AiTopic.greeting,
      'اهلا': AiTopic.greeting,
      'help': AiTopic.help,
    };
    for (final e in cases.entries) {
      test('"${e.key}" → ${e.value.name}', () => expect(OfflineSmartChargeAi.topicOf(e.key), e.value));
    }

    test('answers are in the language of the question', () {
      expect(ai.answer('What is the 650 kWh cliff?', facts).lang, 'en');
      final r = ai.answer('إيه هي شريحة 650؟', facts);
      expect(r.lang, 'ar');
      expect(RegExp(r'[؀-ۿ]').hasMatch(r.text), isTrue);
    });

    test('numbers match the computation: what-if 20 A', () {
      final r = ai.answer('What if I charge at 20 A?', facts).text;
      // 40 kWh × 30 % / 0.9 = 13.3 kWh; 20 A × 230 V = 4.6 kW → 2 h 54 min; 16 A = 3.68 kW → 3 h 37 min.
      expect(r, contains('4.6 kW'));
      expect(r, contains('13.3 kWh'));
      expect(r, contains('2 h 54 min'));
      expect(r, contains('3 h 37 min'));
      expect(r, contains('43 min faster'));
    });

    test('cliff answer uses the tariff and the month-to-date total', () {
      final r = ai.answer('What is the 650 kWh cliff?', facts).text;
      expect(r, contains('650'));
      expect(r, contains('≈ 50 kWh left'), reason: '650 − 600');
    });

    test('cost answer = CliffAnalysis of the session', () {
      final f = AiFacts(monthToDateKwh: 600, sessionKwh: 10);
      final r = ai.answer('How much will it cost?', f).text;
      expect(r, contains('10 kWh'));
      expect(r, contains('EGP'));
    });

    test('refusals: start without RFID, GPIO, current, real SoC', () {
      expect(ai.answer('Can you start charging without a card?', facts).text, contains('cannot start charging'));
      final all = ai.answer('What can the system not do?', facts).text;
      expect(all, contains('RFID'));
      expect(all, contains('GPIO'));
      expect(all, contains('cannot change the charging current'));
      expect(all, contains('state of charge'));
      final ar = ai.answer('إيه اللي النظام مايقدرش يعمله؟', facts).text;
      expect(ar, contains('RFID'));
    });

    test('fault and Edge-AI explanations', () {
      expect(ai.explainFault(FaultCode.contactorWelded, 'en'), contains('> 4 A for 5 s'));
      expect(ai.explainFault(FaultCode.overcurrent, 'ar'), contains('20 أمبير'));
      for (final c in AnomalyClass.values) {
        expect(ai.explainAnomaly(c, lang: 'en'), contains(c.label));
        expect(ai.explainAnomaly(c, lang: 'ar'), isNotEmpty);
      }
    });

    test('scenario explanation: step by step, numbers equal the twin results', () {
      final now = DateTime(2026, 11, 18, 21);
      const s = ScenarioInputs(capacityKwh: 40, startSocPct: 30, targetSocPct: 80, powerSource: PowerSource.manual, manualPowerKw: 3.68, departureMin: 7 * 60);
      final e = evaluateScenario(s, ScenarioContext(nowMs: now.millisecondsSinceEpoch, tzOffsetMin: now.timeZoneOffset.inMinutes, voltageV: 230, chargerLimitA: 20));
      final r = e.comparison!.of(e.comparison!.recommended!)!;
      final text = ai.explainScenario(e, s, lang: 'en', time: _time, facts: const AiFacts(monthToDateKwh: 300));
      for (final step in ['1) Energy', '2) Power', '3) Duration', '4) Cost', '5) Feasibility', ') Recommendation']) {
        expect(text, contains(step));
      }
      expect(text, contains('22.2 kWh from the wall'), reason: '40 × 50 % / 0.9');
      expect(text, contains(_time(r.completionMs!)));
      expect(text, contains('ready before 07:00'));
      final nums = RegExp(r'^(\d)\) ', multiLine: true).allMatches(text).map((m) => int.parse(m.group(1)!)).toList();
      expect(nums, List.generate(nums.length, (i) => i + 1), reason: 'steps numbered without gaps');
      final ar = ai.explainScenario(e, s, lang: 'ar', time: _time);
      expect(ar, contains('22.2 ك.و.س من الحائط'));
    });

    test('incomplete scenario → asks for the missing inputs, never invents numbers', () {
      final e = evaluateScenario(const ScenarioInputs(), const ScenarioContext(nowMs: 0, tzOffsetMin: 0));
      expect(ai.explainScenario(e, const ScenarioInputs(), lang: 'en', time: _time), contains('Battery capacity'));
    });
  });

  group('SmartChargeAi — Gemini with automatic fallback', () {
    test('Gemini answers → badge Gemini', () async {
      final s = SmartChargeAi(gemini: (_) async => const GeminiReply.ok('From Gemini.'));
      final a = await s.explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en');
      expect(a.source, AiSource.gemini);
      expect(a.text, 'From Gemini.');
      expect(a.source.badge, 'Gemini');
    });

    test('no key / not paired → Offline AI', () async {
      final s = SmartChargeAi(gemini: (_) async => const GeminiReply.failed('NOT_CONFIGURED'));
      final a = await s.explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en');
      expect(a.source, AiSource.offline);
      expect(a.source.badge, 'Offline AI');
      expect(a.fallbackReason, 'NOT_CONFIGURED');
      final none = await SmartChargeAi().explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en');
      expect(none.source, AiSource.offline);
    });

    test('timeout (> 8 s) → Offline AI', () async {
      final never = Completer<GeminiReply>();
      final s = SmartChargeAi(gemini: (_) => never.future, geminiTimeout: const Duration(milliseconds: 50));
      final a = await s.explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en');
      expect(a.source, AiSource.offline);
      expect(a.fallbackReason, 'TIMEOUT');
      expect(SmartChargeAi().geminiTimeout, const Duration(seconds: 8));
    });

    test('offline (network exception) → Offline AI; empty Gemini text is never shown', () async {
      final s = SmartChargeAi(gemini: (_) async => throw Exception('SocketException'));
      expect((await s.explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en')).fallbackReason, 'OFFLINE');
      final e = SmartChargeAi(gemini: (_) async => const GeminiReply.ok('  '));
      expect((await e.explain(prompt: 'p', offlineAnswer: () => 'offline', lang: 'en')).source, AiSource.offline);
    });

    test('both fail → a helpful message, never a raw error', () async {
      final s = SmartChargeAi(gemini: (_) async => throw Exception('x'));
      final a = await s.explain(prompt: 'p', offlineAnswer: () => throw StateError('boom'), lang: 'en');
      expect(a.text, contains('computed results above are correct'));
      expect(a.text, isNot(contains('boom')));
    });

    test('capability questions never go to Gemini (fixed facts)', () async {
      var called = false;
      final s = SmartChargeAi(gemini: (_) async {
        called = true;
        return const GeminiReply.ok('sure, I can');
      });
      final a = await s.ask('Can you start charging without a card?', facts);
      expect(called, isFalse);
      expect(a.source, AiSource.offline);
      expect(a.text, contains('cannot start charging'));
    });

    test('Gemini markdown is shown as plain text', () async {
      final s = SmartChargeAi(gemini: (_) async => const GeminiReply.ok('- **Status:** `CHARGING`\n## Cost\n* ≈ 48 EGP'));
      final a = await s.explain(prompt: 'p', offlineAnswer: () => 'x', lang: 'en');
      expect(a.text, '• Status: CHARGING\nCost\n• ≈ 48 EGP');
      expect(a.source, AiSource.gemini);
    });

    test('Arabic prompt asks Gemini for Arabic', () async {
      String? sent;
      final s = SmartChargeAi(gemini: (p) async {
        sent = p;
        return const GeminiReply.ok('تمام');
      });
      await s.ask('إيه هي شريحة 650؟', facts);
      expect(sent, contains('Answer in Arabic'));
    });
  });

  group('Assistant — Q&A path and source badges', () {
    AssistantController make({Future<AiAnswer> Function(String)? answerer}) => AssistantController(
          intents: FallbackIntentSource(primary: null),
          simulator: () => null,
          answerer: answerer,
          contextFor: (now) => planContextFor(const SimConfig(), now: now, currentChargerSettingA: 16, tariff: ElectricityTariff.egyptCurrentApprox, billingStartDay: 1),
        );

    test('a tariff question is answered with a badge (Offline AI) and never executes', () async {
      final c = make(answerer: (q) => SmartChargeAi().ask(q, facts));
      await c.send('What is the 650 kWh cliff?');
      expect(c.turns.last.source, AiSource.offline);
      expect(c.turns.last.text, contains('650'));
      expect(c.executions, 0);
      expect(c.result, isNull);
    });

    test('a goal still goes to the planner (offline parser) with the Offline AI badge', () async {
      final c = make(answerer: (q) => SmartChargeAi().ask(q, facts));
      await c.send('from 30% to 80%, 40 kWh battery, ready by 7 am');
      expect(c.turns.where((t) => t.role == TurnRole.assistant).last.source, AiSource.offline);
    });

    test('Gemini answers carry the Gemini badge', () async {
      final c = make(answerer: (q) => SmartChargeAi(gemini: (_) async => const GeminiReply.ok('Gemini says hi')).ask(q, facts));
      await c.send('hello');
      expect(c.turns.last.source, AiSource.gemini);
      expect(c.turns.last.text, 'Gemini says hi');
    });

    test('capability question → fixed facts, Offline AI badge', () async {
      final c = make(answerer: (q) => SmartChargeAi().ask(q, facts));
      await c.send('تقدر تعرف نسبة البطارية؟');
      expect(c.turns.last.source, AiSource.offline);
    });
  });

  group('Twin scene — animation state mapping', () {
    test('phase → status light', () {
      const want = {
        RunPhase.idle: StatusLight.idle,
        RunPhase.authorizing: StatusLight.authorized,
        RunPhase.charging: StatusLight.charging,
        RunPhase.paused: StatusLight.paused,
        RunPhase.fault: StatusLight.fault,
        RunPhase.gridLost: StatusLight.off,
        RunPhase.finished: StatusLight.idle,
      };
      for (final e in want.entries) {
        expect(visualsFor(phase: e.key, powerW: 0).light, e.value, reason: e.key.name);
      }
      expect(statusLightColor(StatusLight.charging), const Color(0xFF34D399));
      expect(statusLightColor(StatusLight.fault), const Color(0xFFFF4D5E));
      expect(statusLightColor(StatusLight.authorized), const Color(0xFF22D3EE));
      expect(statusLightColor(StatusLight.paused), const Color(0xFFF5B83D));
    });

    test('power → flow speed and brightness (0 W = no flow)', () {
      expect(visualsFor(phase: RunPhase.charging, powerW: 0).flowing, isFalse);
      final lo = visualsFor(phase: RunPhase.charging, powerW: 1500);
      final hi = visualsFor(phase: RunPhase.charging, powerW: 4600);
      expect(hi.flowSpeed, greaterThan(lo.flowSpeed));
      expect(hi.flowBrightness, greaterThan(lo.flowBrightness));
      expect(visualsFor(phase: RunPhase.paused, powerW: 3600).flowing, isFalse, reason: 'paused → no flow');
    });

    test('SoC → fill; events → flicker / dim / alert; speed scales animations', () {
      expect(visualsFor(phase: RunPhase.charging, powerW: 3600, socPct: 65).socFill, closeTo(0.65, 1e-9));
      expect(visualsFor(phase: RunPhase.charging, powerW: 3600, voltageSag: true).flicker, isTrue);
      expect(visualsFor(phase: RunPhase.gridLost, powerW: 0).dim, isTrue);
      final f = visualsFor(phase: RunPhase.fault, powerW: 0);
      expect(f.alertPulse && f.safetyStop, isTrue);
      final s1 = visualsFor(phase: RunPhase.charging, powerW: 3600, speed: 1);
      final s600 = visualsFor(phase: RunPhase.charging, powerW: 3600, speed: 600);
      expect(s600.flowSpeed / s1.flowSpeed, closeTo(s600.timeScale, 1e-9));
      expect(animationScaleFor(1), 1);
      expect(animationScaleFor(600), greaterThan(animationScaleFor(60)));
    });

    Widget host(Widget w, {bool disableAnimations = false}) => MaterialApp(
          home: MediaQuery(data: MediaQueryData(disableAnimations: disableAnimations), child: Scaffold(body: w)),
        );

    testWidgets('2.5D scene renders, animates, and needs no network or asset file', (tester) async {
      final v = visualsFor(phase: RunPhase.charging, powerW: 3600, socPct: 55, speed: 600);
      await tester.pumpWidget(host(RunScene(visuals: v, powerLabel: '3.60 kW', socLabel: '55 % est.')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(RunScene), findsOneWidget);
      expect(find.text('SIMULATED'), findsOneWidget, reason: 'SIMULATED badge always visible');
      expect(find.text('55 % est.'), findsOneWidget);
      final st = tester.state<RunSceneState>(find.byType(RunScene));
      expect(st.reduced, isFalse);
      expect(st.ticking, isTrue, reason: 'animated by the simulated values');
      // Drag rotates, double-tap resets.
      await tester.drag(find.byType(RunScene), const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(host(const SizedBox()));
      await tester.pump(const Duration(milliseconds: 500)); // let the double-tap timer expire
    });

    testWidgets('reduce-motion path: OS setting or "Reduce effects" → static scene', (tester) async {
      final v = visualsFor(phase: RunPhase.fault, powerW: 0, socPct: 40);
      await tester.pumpWidget(host(RunScene(visuals: v), disableAnimations: true));
      expect(tester.state<RunSceneState>(find.byType(RunScene)).reduced, isTrue);
      expect(tester.state<RunSceneState>(find.byType(RunScene)).ticking, isFalse, reason: 'no ticker running');
      expect(find.text('SAFETY STOP'), findsOneWidget);
      await tester.pumpWidget(host(RunScene(visuals: v, reduceEffects: true)));
      expect(tester.state<RunSceneState>(find.byType(RunScene)).reduced, isTrue);
    });

    testWidgets('AI widgets: source badge + reveal text (instant with reduce motion)', (tester) async {
      await tester.pumpWidget(host(const Column(children: [
        AiSourceBadge(source: AiSource.offline),
        AiSourceBadge(source: AiSource.gemini),
        RevealText('one two three', reduceMotion: true),
      ])));
      expect(find.text('Offline AI'), findsOneWidget);
      expect(find.text('Gemini'), findsOneWidget);
      expect(find.byKey(const Key('ai-source-offline')), findsOneWidget);
    });
  });

  group('Offline planner (validated locally)', () {
    LocalPlannerContext ctx(DateTime now) => LocalPlannerContext(now: now, tariff: ElectricityTariff.egyptCurrentApprox, monthToDateKwh: 300, time: _time);

    test('Egyptian Arabic goal: ready-by parsed, missing inputs asked', () {
      final now = DateTime(2026, 11, 18, 21);
      final g = mergeMessage(const {}, 'عايز العربية تكون جاهزة الساعة 7 الصبح', now);
      final dep = DateTime.fromMillisecondsSinceEpoch((g['departureAtMs'] as num).toInt());
      expect((dep.hour, dep.minute), (7, 0));
      expect(dep.day, 19, reason: 'tomorrow morning');
      final j = localPlannerResponse(g, ctx(now));
      expect((j['questions'] as List).map((q) => q['field']), containsAll(['currentSocPct', 'targetSocPct']));
      expect(j['plan'], isNull);
    });

    test('complete goal → plan in the backend shape with an Offline AI explanation', () {
      final now = DateTime(2026, 11, 18, 21);
      final g = {...mergeMessage(const {}, 'from 30% to 80%, 40 kWh battery, ready by 7 am', now)};
      final j = localPlannerResponse(g, ctx(now));
      final plan = j['plan'] as Map;
      expect(plan['recommendedId'], isNotNull);
      expect(plan['targetFeasible'], isTrue);
      final now0 = (plan['scenarios'] as List).firstWhere((s) => s['id'] == 'NOW');
      expect((now0['energyWh'] as num) / 1000, closeTo(22.22, 0.01));
      expect((j['explanation'] as Map)['source'], 'OFFLINE_AI');
      expect(j['source'], 'LOCAL');
      expect((j['notes'] as List).single, contains('validated locally'));
    });
  });

  group('Offline missions + live run', () {
    test('create → approve → runs on the virtual wallbox → completed with a summary', () async {
      final svc = VirtualWallboxService(day: DateTime(2026, 11, 18));
      await svc.connect();
      svc.setExternalClock(true);
      final run = TwinRunController(control: () => svc, authorizeDelay: Duration.zero);
      final store = LocalMissionStore(run: run);
      final m = store.create(const RunPlan(capacityKwh: 40, startSocPct: 50, targetSocPct: 80), title: 't');
      expect(m.status, LocalMissionStatus.awaitingApproval);
      expect(LocalMission.validation, 'validated locally');
      expect(await store.approve(m.id), isTrue);
      expect(m.status, LocalMissionStatus.active);
      for (var i = 0; i < 200 && m.status == LocalMissionStatus.active; i++) {
        svc.advanceForTest(const Duration(milliseconds: 250));
      }
      expect(m.status, LocalMissionStatus.completed);
      await _until(() => m.summary != null && m.summary!.contains('kWh'));
      expect(m.summary, contains('kWh'));
      await svc.dispose();
    });

    test('approval without a virtual wallbox is refused (never reaches hardware)', () async {
      final run = TwinRunController(control: () => null, authorizeDelay: Duration.zero);
      final store = LocalMissionStore(run: run);
      final m = store.create(const RunPlan(capacityKwh: 40, startSocPct: 50, targetSocPct: 80), title: 't');
      expect(await store.approve(m.id), isFalse);
      expect(m.status, LocalMissionStatus.awaitingApproval);
    });
  });

  group('Demo tour', () {
    test('9 steps, Arabic default, every caption in both languages, runs fully offline', () async {
      final svc = VirtualWallboxService(day: DateTime(2026, 11, 18));
      await svc.connect();
      svc.setExternalClock(true);
      final run = TwinRunController(control: () => svc, authorizeDelay: Duration.zero);
      final tour = DemoTour(control: () => svc, run: run, ai: SmartChargeAi(), clock: () => DateTime(2026, 11, 18, 21));
      expect(TourStep.values, hasLength(9));
      expect(tour.lang, 'ar');
      for (final c in tourCaptions.values) {
        expect(c.ar, isNotEmpty);
        expect(c.en, isNotEmpty);
        expect(RegExp(r'[؀-ۿ]').hasMatch(c.ar), isTrue);
      }
      await tour.start();
      expect(svc.snapshot.state, ChargingStatus.charging, reason: '1: live dashboard');
      await tour.next();
      svc.advanceForTest(const Duration(seconds: 2));
      expect(svc.snapshot.state, isNot(ChargingStatus.charging), reason: '2: RFID only, nothing charging');
      await tour.next();
      expect(tour.goal['departureAtMs'], isNotNull, reason: '3: goal parsed offline');
      await tour.next();
      expect(tour.planExplanation!.source, AiSource.offline, reason: '4: no Gemini wired → Offline AI');
      expect((tour.plannerResponse!['plan'] as Map)['recommendedId'], isNotNull);
      await tour.next();
      expect(run.speed, 600, reason: '5: run at 600×');
      expect(run.phase, RunPhase.charging);
      svc.advanceForTest(const Duration(seconds: 1));
      await tour.next();
      for (var i = 0; i < 12; i++) {
        svc.advanceForTest(const Duration(milliseconds: 250));
      }
      expect(run.anomaly, AnomalyClass.overcurrentCreep, reason: '6: Edge-AI alert');
      await tour.next();
      expect(run.phase, RunPhase.fault, reason: '7: safety stop');
      expect(svc.snapshot.contactorClosed, isFalse);
      await tour.next();
      await _until(() => run.summaryExplanation != null);
      expect(run.facts, isNotNull, reason: '8: summary');
      await tour.next();
      expect(tour.limitsAnswer!.text, contains('RFID'), reason: '9: what it cannot do');
      expect(tour.last, isTrue);
      tour.setLang('en');
      expect(tour.text, contains('cannot start charging'));
      await svc.dispose();
    });
  });

  group('Isolation — no path to the real ESP32 from any new feature', () {
    test('AI, run, missions, tour, scene and new screens import no physical service, gate or DI root', () {
      final roots = [
        ...iso.dartFiles('lib/ai'),
        'lib/twin/twin_run.dart',
        'lib/twin/run_visuals.dart',
        'lib/state/local_missions.dart',
        'lib/state/local_planner.dart',
        'lib/demo/demo_tour.dart',
        'lib/widgets/twin/run_scene.dart',
        'lib/widgets/ai/ai_widgets.dart',
      ];
      final files = iso.closure(roots);
      expect(iso.offenders(files, [...iso.physical, 'lib/state/wallbox_controller.dart']).toList(), isEmpty);
    });

    test('the AI engine is pure: no state, no simulator, no services', () {
      final files = iso.closure(iso.dartFiles('lib/ai'));
      expect(iso.offenders(files, [...iso.physical, 'lib/state/', 'lib/simulator/', 'lib/screens/']).toList(), isEmpty);
    });

    test('the live run only ever issues SIM-origin commands (virtual wallbox rejects anything else)', () async {
      final svc = VirtualWallboxService(day: DateTime(2026, 11, 18));
      await svc.connect();
      svc.setExternalClock(true);
      final run = TwinRunController(control: () => svc, authorizeDelay: Duration.zero);
      await run.start(const RunPlan(capacityKwh: 40, startSocPct: 50, targetSocPct: 80), speed: 60);
      for (final e in RunEvent.values) {
        run.inject(e);
        svc.advanceForTest(const Duration(milliseconds: 500));
      }
      await run.stop();
      expect(svc.engine.events.where((e) => e.message.contains('origin') && !e.message.contains('SIM')), isEmpty);
      await svc.dispose();
    });
  });
}
