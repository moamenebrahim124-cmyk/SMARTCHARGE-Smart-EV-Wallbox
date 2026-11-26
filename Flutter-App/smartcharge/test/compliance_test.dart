// Final delivery compliance pass (2026-11-17): welded-contactor fault, named
// fault notifications, AI timeout/fallback, Twin "ready by 7 AM" in English and
// Arabic (SoC always user-entered), Arabic coverage of the core screens, no
// placeholder tiles.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/assistant_intent.dart';
import 'package:smartcharge/assistant/intent_source.dart';
import 'package:smartcharge/assistant/local_intent_source.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/l10n/l10n.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/state/wallbox_controller.dart';
import 'package:smartcharge/widgets/common/status_presentation.dart';

CommandRequest sim(WallboxCommand c) => CommandRequest(c, origin: DataSource.sim);
final t0 = DateTime(2026, 11, 17, 21, 0);

AssistantController rig(IntentSource src, VirtualWallboxService s) => AssistantController(
      intents: src,
      simulator: () => s,
      clock: () => t0,
      contextFor: (now) => planContextFor(s.config,
          now: now, currentChargerSettingA: s.snapshot.chargerSettingA, tariff: ElectricityTariff.egyptResidential2026),
    );

class _Hanging implements IntentSource {
  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) =>
      Completer<IntentOutcome>().future; // never completes
}

class _Throwing implements IntentSource {
  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async =>
      throw StateError('boom');
}

void main() {
  group('welded contactor (SIMULATED)', () {
    VirtualWallbox charging() {
      final w = VirtualWallbox(config: const SimConfig(houseProfile: HouseProfile.quiet));
      expect(w.quickStart().ok, isTrue);
      w.advance(const Duration(seconds: 10));
      return w;
    }

    test('current keeps flowing after STOP → CONTACTOR_WELDED after 5 s, charging blocked', () {
      final w = charging();
      w.triggerAbnormal(SimAbnormal.weldedContactor);
      expect(w.handle(sim(WallboxCommand.stopCharging)).ok, isTrue);
      expect(w.contactorClosed, isFalse, reason: 'commanded OPEN');
      w.advance(const Duration(seconds: 3));
      expect(w.snapshot.faults, isNot(contains(FaultCode.contactorWelded)), reason: 'not before 5 s');
      expect(w.measurements.current, greaterThan(4), reason: 'current still flows through the welded contacts');
      w.advance(const Duration(seconds: 5));
      expect(w.snapshot.faults, contains(FaultCode.contactorWelded));
      expect(w.state, ChargingStatus.fault);
      expect(w.handle(sim(WallboxCommand.requestAuthorization)).ok, isFalse, reason: 'blocking fault');
      final f = w.frame(1);
      expect(f.status.contactorState, ContactorState.fault);
      expect(f.faults, contains(FaultCode.contactorWelded));
      expect(f.origin, DataSource.sim, reason: 'labelled SIMULATED');
    });

    test('normal stop (no weld): current falls to 0, no welded fault', () {
      final w = charging();
      expect(w.handle(sim(WallboxCommand.stopCharging)).ok, isTrue);
      w.advance(const Duration(seconds: 30));
      expect(w.snapshot.faults, isNot(contains(FaultCode.contactorWelded)));
      expect(w.measurements.current ?? 0, lessThan(0.5));
    });

    test('CONTACTOR_WELDED decodes from the firmware wire name and has user text', () {
      expect(FaultCode.fromWire('CONTACTOR_WELDED'), FaultCode.contactorWelded);
      expect(faultMessage(FaultCode.contactorWelded).body, contains('RCCB'));
    });
  });

  group('fault notifications name the fault', () {
    test('welded first, then contactor, overcurrent, sensor faults', () {
      expect(faultAlertTitle({FaultCode.currentSensor, FaultCode.contactorWelded}), 'Possible welded contactor');
      expect(faultAlertTitle({FaultCode.contactor}), 'Contactor not responding');
      expect(faultAlertTitle({FaultCode.overcurrent}), 'Current limit exceeded');
      expect(faultAlertTitle({FaultCode.voltageSensor}), 'Voltage sensor fault');
      expect(faultAlertTitle({FaultCode.currentSensor}), 'Current sensor fault');
      expect(faultAlertTitle({FaultCode.rfidReader}), 'Wallbox needs attention');
      for (final t in ['Possible welded contactor', 'Voltage sensor fault', 'Current sensor fault', 'Wallbox needs attention']) {
        expect(L10n.phraseAr(t), isNotNull, reason: 'Arabic for "$t"');
      }
    });
  });

  group('AI fallback (Gemini → offline parser)', () {
    test('a hanging cloud call times out and the offline parser answers', () async {
      final src = FallbackIntentSource(primary: _Hanging(), primaryTimeout: const Duration(milliseconds: 50));
      final out = await src.extract('Make my car ready by 7 AM');
      expect(out, isA<IntentOk>());
      expect(src.lastSource, 'local');
      expect(src.lastPrimaryFailure, 'TIMEOUT');
    });

    test('a throwing cloud call falls back too', () async {
      final src = FallbackIntentSource(primary: _Throwing());
      expect(await src.extract('عايز العربية جاهزة الساعة 7 الصبح'), isA<IntentOk>());
      expect(src.lastPrimaryFailure, 'ERROR');
    });
  });

  group('parser: quantities are not clock times', () {
    test('"at 10%", "at 16 A", "at 7 kWh" never set a deadline; "at 7 am" does', () {
      expect(LocalIntentSource.parse('battery is at 10%, I want 90%').intent.slots.deadlineTime, isNull);
      expect(LocalIntentSource.parse('charge at 16 A').intent.slots.deadlineTime, isNull);
      expect(LocalIntentSource.parse('add energy at 7 kWh').intent.slots.deadlineTime, isNull);
      expect(LocalIntentSource.parse('ready at 7 am').intent.slots.deadlineTime, '07:00');
      expect(LocalIntentSource.parse('ready by 7 a.m.').intent.slots.deadlineTime, '07:00');
      expect(LocalIntentSource.parse('البطارية على 10% وعايزها الساعة 7 الصبح').intent.slots.deadlineTime, '07:00');
    });
  });

  group('Digital Twin: ready by 7 AM (English and Arabic)', () {
    Future<void> check(List<String> turns) async {
      final s = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      final c = rig(FallbackIntentSource(primary: null), s);
      await c.send(turns.first);
      expect(c.goal.deadline, DateTime(2026, 11, 18, 7));
      expect(c.result, isNull, reason: 'SoC and capacity are never assumed — the assistant asks');
      expect(c.goal.currentSocPct, isNull);
      for (final t in turns.skip(1)) {
        await c.send(t);
      }
      final r = c.result!;
      expect(r.requiredAcWh, greaterThan(0), reason: 'energy');
      expect(r.options, isNotEmpty, reason: 'plans / alternatives');
      final o = r.options.first;
      expect(o.duration, greaterThan(Duration.zero), reason: 'duration');
      expect(o.costEgp, greaterThan(0), reason: 'cost');
      expect(o.meetsDeadline, isNotNull, reason: 'feasibility');
      expect(o.assumptions, isNotEmpty, reason: 'assumptions');
      expect(c.executions, 0);
    }

    test('English: "Make my car ready by 7 AM"', () => check(['Make my car ready by 7 AM', 'battery is at 35%, I want 80%, 50 kWh battery']));
    test('Arabic: "عايز العربية تكون جاهزة الساعة 7 الصبح"',
        () => check(['عايز العربية تكون جاهزة الساعة 7 الصبح', 'البطارية 35% وعايز 80% والسعة 50 كيلوواط ساعة']));

    test('infeasible by 7 AM → explained with alternatives, never executed', () async {
      final s = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      final c = AssistantController(
        intents: FallbackIntentSource(primary: null),
        simulator: () => s,
        clock: () => DateTime(2026, 11, 18, 5, 0),
        contextFor: (now) => planContextFor(s.config,
            now: now, currentChargerSettingA: s.snapshot.chargerSettingA, tariff: ElectricityTariff.egyptResidential2026),
      );
      await c.send('Make my car ready by 7 AM');
      await c.send('battery is at 10%, I want 90%, 60 kWh battery');
      final r = c.result;
      expect(r, isNotNull, reason: '${c.turns.map((t) => t.text).join(" || ")} goal ${c.goal.currentSocPct} ${c.goal.targetSocPct} ${c.goal.batteryCapacityKwh} ${c.goal.deadline}');
      r!;
      expect(r.targetFeasible, isFalse, reason: '2 h cannot add ~48 kWh');
      expect(r.options.any((o) => o.meetsDeadline == true), isTrue, reason: 'a feasible alternative (lower target) is offered');
      expect(r.options.length, greaterThan(1), reason: 'alternatives offered');
      expect(c.executions, 0);
    });
  });

  group('Arabic coverage and no placeholders', () {
    const core = [
      'lib/screens/twin/planner_view.dart', 'lib/screens/twin/lab_view.dart', 'lib/screens/twin/twin_screen.dart',
      'lib/screens/charging/start_charging_sheet.dart', 'lib/screens/charging/stop_charging_dialog.dart',
      'lib/screens/assistant/assistant_screen.dart', 'lib/screens/simulator/simulator_screen.dart',
      'lib/screens/sessions/session_detail_screen.dart', 'lib/screens/sessions/sessions_screen.dart',
      'lib/screens/settings/settings_screen.dart', 'lib/screens/settings/tariff_screen.dart',
      'lib/screens/settings/connection_screen.dart', 'lib/screens/welcome/welcome_screen.dart',
      'lib/screens/charger/charger_screen.dart',
    ];

    test('every trs() phrase on the core screens has an Arabic translation', () {
      final re = RegExp(r"trs\('([^'$\\]+)'\)");
      final missing = <String>[];
      var n = 0;
      for (final f in core) {
        for (final m in re.allMatches(File(f).readAsStringSync())) {
          n++;
          if (L10n.phraseAr(m.group(1)!) == null) missing.add('${f.split('/').last}: ${m.group(1)}');
        }
      }
      expect(n, greaterThan(150));
      expect(missing, isEmpty);
    });

    test('Settings has no "coming soon" placeholder tiles', () {
      expect(File('lib/screens/settings/settings_screen.dart').readAsStringSync(), isNot(contains('comingSoon: true')));
    });
  });
}
