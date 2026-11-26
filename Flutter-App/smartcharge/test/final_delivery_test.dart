// Final-delivery additions (2026-11-17): assistant capability limits,
// language/theme persistence.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/assistant_intent.dart';
import 'package:smartcharge/assistant/capability_limits.dart';
import 'package:smartcharge/assistant/intent_source.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/l10n/l10n.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/state/app_settings.dart';

class _CountingSource implements IntentSource {
  int calls = 0;
  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async {
    calls++;
    return const IntentFailed('AI_UNAVAILABLE');
  }
}

void main() {
  group('assistant states its limits', () {
    test('English capability questions', () {
      expect(limitsAskedAbout('Can you start charging without my card?'), contains(Limit.startCharging));
      expect(limitsAskedAbout('can you read my battery SoC?'), contains(Limit.realSoc));
      expect(limitsAskedAbout('Can you change the charging current?'), contains(Limit.chargerCurrent));
      expect(limitsAskedAbout('can you switch the relay on GPIO12?'), contains(Limit.gpio));
      expect(limitsAskedAbout('can you control the battery management?'), contains(Limit.battery));
    });

    test('Arabic capability questions', () {
      expect(limitsAskedAbout('تقدر تبدأ الشحن من غير كارت؟'), contains(Limit.startCharging));
      expect(limitsAskedAbout('تقدر تعرف نسبة البطارية؟'), contains(Limit.realSoc));
      expect(limitsAskedAbout('ممكن تغير التيار؟'), contains(Limit.chargerCurrent));
      expect(capabilityAnswer('تقدر تعرف نسبة البطارية؟', 'ar'), contains('لا أعرف نسبة شحن البطارية الحقيقية'));
    });

    test('goals with numbers still go to the planner', () {
      expect(limitsAskedAbout('can you charge my car to 80% by 7 am'), isEmpty);
      expect(limitsAskedAbout('عايز العربية تكون جاهزة الساعة 7 الصبح'), isEmpty);
      expect(limitsAskedAbout('From 40% to 80%, 60 kWh battery'), isEmpty);
    });

    test('controller answers locally and never calls the AI for a capability question', () async {
      final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      final src = _CountingSource();
      final c = AssistantController(
        intents: src,
        simulator: () => sim,
        clock: () => DateTime(2026, 11, 17, 21),
        contextFor: (now) => planContextFor(sim.config,
            now: now, currentChargerSettingA: sim.snapshot.chargerSettingA, tariff: ElectricityTariff.egyptResidential2026),
      );
      await c.send('Can you start charging my car without the RFID card?');
      expect(src.calls, 0);
      expect(c.turns.last.text, contains('I cannot start charging'));
      expect(c.turns.last.text, contains('RFID'));
      expect(c.executions, 0);
    });
  });

  group('settings persistence', () {
    test('Arabic default; English choice persists across restarts', () async {
      SharedPreferences.setMockInitialValues({});
      final a = AppSettings(await SharedPreferences.getInstance());
      expect(a.language, AppLanguage.ar);
      a.language = AppLanguage.en;
      final b = AppSettings(await SharedPreferences.getInstance());
      expect(b.language, AppLanguage.en);
      expect(b.language.rtl, isFalse);
    });

    test('theme choice persists', () async {
      SharedPreferences.setMockInitialValues({});
      final a = AppSettings(await SharedPreferences.getInstance());
      a.themeMode = ThemeMode.light;
      final b = AppSettings(await SharedPreferences.getInstance());
      expect(b.themeMode, ThemeMode.light);
    });
  });
}
