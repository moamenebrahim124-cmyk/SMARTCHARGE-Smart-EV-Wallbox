// Offline natural-language goal parser (2026-11-17): Digital Twin goals work
// without Gemini / network. Deterministic; plans still run only on the
// Simulator and never execute without the approval button.

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/assistant_intent.dart';
import 'package:smartcharge/assistant/intent_source.dart';
import 'package:smartcharge/assistant/local_intent_source.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

final t0 = DateTime(2026, 11, 17, 21, 0);

AssistantController rig(IntentSource src, VirtualWallboxService sim) => AssistantController(
      intents: src,
      simulator: () => sim,
      clock: () => t0,
      contextFor: (now) => planContextFor(sim.config,
          now: now, currentChargerSettingA: sim.snapshot.chargerSettingA, tariff: ElectricityTariff.egyptResidential2026),
    );

class _Failing implements IntentSource {
  int calls = 0;
  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async {
    calls++;
    return const IntentFailed('AI_UNAVAILABLE');
  }
}

void main() {
  group('LocalIntentSource.parse', () {
    test('brief example: "عايز العربية تكون جاهزة الساعة 7 الصبح"', () {
      final r = LocalIntentSource.parse('عايز العربية تكون جاهزة الساعة 7 الصبح');
      expect(r.intent.language, 'ar');
      expect(r.intent.kind, AssistantIntentKind.setGoal);
      expect(r.intent.slots.deadlineTime, '07:00');
      expect(r.intent.slots.deadlineAmPmAmbiguous, isFalse);
    });

    test('Arabic-Indic digits, from/to SoC, capacity, tomorrow', () {
      final r = LocalIntentSource.parse('اشحن من ٣٠٪ ل ٨٠٪ البطارية ٦٠ كيلوواط ساعة بكرة الساعة ٧ الصبح');
      final s = r.intent.slots;
      expect(s.currentSocPct, 30);
      expect(s.targetSocPct, 80);
      expect(s.batteryCapacityKwh, 60);
      expect(s.deadlineTime, '07:00');
      expect(s.deadlineDay, 'tomorrow');
    });

    test('evening Arabic and English pm; ambiguous hour flagged', () {
      expect(LocalIntentSource.parse('جاهزة الساعة 9 بالليل').intent.slots.deadlineTime, '21:00');
      expect(LocalIntentSource.parse('ready by 7:30 pm, 16 A').intent.slots.deadlineTime, '19:30');
      expect(LocalIntentSource.parse('ready by 7:30 pm, 16 A').intent.slots.chargerSettingA, 16);
      final amb = LocalIntentSource.parse('ready by 7').intent.slots;
      expect(amb.deadlineTime, '07:00');
      expect(amb.deadlineAmPmAmbiguous, isTrue, reason: 'the controller asks AM or PM');
    });

    test('English current/target and kWh to add', () {
      final s = LocalIntentSource.parse('battery is at 25%, I want 90%, 75 kWh battery').intent.slots;
      expect(s.currentSocPct, 25);
      expect(s.targetSocPct, 90);
      expect(s.batteryCapacityKwh, 75);
      expect(LocalIntentSource.parse('add 12 kWh by 6 am').intent.slots.targetKwh, 12);
    });

    test('out-of-range values are rejected, not clamped', () {
      final r = LocalIntentSource.parse('charge to 140% with 40 A');
      expect(r.intent.slots.targetSocPct, isNull);
      expect(r.intent.slots.chargerSettingA, isNull, reason: 'design limit 20 A single phase');
      expect(r.invalid.map((i) => i.field), containsAll(['targetSocPct', 'chargerSettingA']));
    });

    test('intent kinds: cost, feasibility, compare, explain, simulate, clarify', () {
      expect(LocalIntentSource.parse('هتكلف كام لو شحنت ل 80%').intent.kind, AssistantIntentKind.estimateCost);
      expect(LocalIntentSource.parse('هيلحق يوصل 80% الساعة 7 الصبح؟').intent.kind, AssistantIntentKind.checkFeasibility);
      expect(LocalIntentSource.parse('compare now vs 11 pm to 80%').intent.kind, AssistantIntentKind.comparePlans);
      expect(LocalIntentSource.parse('why this plan?').intent.kind, AssistantIntentKind.explain);
      final sim = LocalIntentSource.parse('simulate low voltage').intent;
      expect(sim.kind, AssistantIntentKind.simulateEvent);
      expect(sim.event, SimEventRequest.lowVoltage);
      expect(LocalIntentSource.parse('hello').intent.kind, AssistantIntentKind.clarify);
    });
  });

  group('controller end-to-end without Gemini', () {
    test('cloud unavailable → local parser → questions → plan (never executes)', () async {
      final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      final failing = _Failing();
      final src = FallbackIntentSource(primary: failing);
      final c = rig(src, sim);
      await c.send('عايز العربية تكون جاهزة الساعة 7 الصبح');
      expect(failing.calls, 1);
      expect(src.lastSource, 'local');
      expect(src.lastPrimaryFailure, 'AI_UNAVAILABLE');
      expect(c.goal.deadline, DateTime(2026, 11, 18, 7));
      expect(c.aiUnavailable, isFalse);
      await c.send('البطارية 35% وعايز 80% والسعة 50 كيلوواط ساعة');
      expect(c.goal.currentSocPct, 35);
      expect(c.goal.targetSocPct, 80);
      expect(c.goal.batteryCapacityKwh, 50);
      final res = c.result;
      expect(res, isNotNull);
      expect(res!.requiredAcWh, greaterThan(0));
      expect(c.executions, 0, reason: 'planning never executes; approval is a button in the Simulator');
      expect(sim.snapshot.state.name, isNot('charging'));
    });
  });
}
