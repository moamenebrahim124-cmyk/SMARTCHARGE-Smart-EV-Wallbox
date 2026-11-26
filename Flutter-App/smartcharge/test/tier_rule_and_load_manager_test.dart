import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/domain/charging_math.dart';
import 'package:smartcharge/domain/load_manager.dart';
import 'package:smartcharge/models/tariff.dart';

void main() {
  const egypt = ElectricityTariff.egyptResidential2026;
  final marginal = egypt.copyWith(rule: TierRule.marginal);
  final whole = egypt.copyWith(rule: TierRule.wholeAtReachedTier);

  group('tariff tier rules', () {
    test('default rule is the existing Egyptian billing rule (unchanged)', () {
      expect(egypt.rule, TierRule.egyptBands);
      expect(egypt.energyCharge(100), closeTo(83, 1e-9));
      expect(egypt.energyCharge(101), closeTo(116.15, 1e-9));
      // Tariffs saved before the rule existed load with the Egyptian rule.
      final legacy = ElectricityTariff.fromJsonString(
          '{"brackets":[{"upTo":50,"rate":0.68},{"upTo":100,"rate":0.98},{"upTo":200,"rate":1.15},{"upTo":350,"rate":1.73},'
          '{"upTo":650,"rate":2.14},{"upTo":1000,"rate":2.41},{"upTo":null,"rate":2.74}],"fee":0}');
      expect(legacy!.rule, TierRule.egyptBands);
    });

    test('marginal: each kWh at the rate of its own bracket', () {
      expect(marginal.energyCharge(120), closeTo(50 * 0.68 + 50 * 0.98 + 20 * 1.15, 1e-9));
      expect(marginal.energyCharge(700), closeTo(50 * 0.68 + 50 * 0.98 + 100 * 1.15 + 150 * 1.73 + 300 * 2.14 + 50 * 2.41, 1e-9));
    });

    test('whole month at the reached bracket', () {
      expect(whole.energyCharge(120), closeTo(120 * 1.15, 1e-9));
      expect(whole.energyCharge(50), closeTo(50 * 0.68, 1e-9));
    });

    test('rule survives JSON round trip and is part of equality', () {
      expect(ElectricityTariff.fromJsonString(marginal.toJsonString()), marginal);
      expect(marginal == egypt, isFalse);
    });

    test('session cost = bill with − bill without; tier crossing for every rule', () {
      // 190 kWh this month + 20 kWh EV session crosses the 200 kWh limit.
      expect(marginal.sessionCost(monthToDateKwh: 190, sessionKwh: 20), closeTo(10 * 1.15 + 10 * 1.73, 1e-9));
      expect(whole.sessionCost(monthToDateKwh: 190, sessionKwh: 20), closeTo(210 * 1.73 - 190 * 1.15, 1e-9));
      expect(egypt.sessionCost(monthToDateKwh: 190, sessionKwh: 20),
          closeTo(egypt.energyCharge(210) - egypt.energyCharge(190), 1e-9));
      // No crossing: marginal = whole-tier within the same bracket.
      expect(marginal.sessionCost(monthToDateKwh: 120, sessionKwh: 10), closeTo(10 * 1.15, 1e-9));
      expect(ChargingMath.tiersCrossed(egypt, 190, 210), [200]);
      expect(ChargingMath.tiersCrossed(egypt, 120, 130), isEmpty);
    });

    test('shared math: P = V·I·PF, energy, duration', () {
      expect(ChargingMath.activePowerW(230, 16, 0.98), closeTo(3606.4, 1e-9));
      expect(ChargingMath.energyWh(3600, const Duration(minutes: 30)), closeTo(1800, 1e-9));
      expect(ChargingMath.durationFor(1800, 3600), const Duration(minutes: 30));
      expect(ChargingMath.durationFor(100, 0), isNull);
      expect(ChargingMath.acWhForBattery(9000, 0.9), closeTo(10000, 1e-9));
      expect(ChargingMath.taperFactor(70, 80), 1);
      expect(ChargingMath.taperFactor(100, 80), closeTo(0.2, 1e-9));
    });
  });

  group('load manager (port of firmware LoadManager.h)', () {
    Duration ms(int v) => Duration(milliseconds: v);

    test('boots UNAVAILABLE; needs 60 s of low readings to become OK', () {
      final lm = LoadManager();
      expect(lm.state, LmState.unavailable);
      for (var t = 0; t <= 59000; t += 250) {
        lm.update(valid: true, houseA: 5, now: ms(t));
      }
      expect(lm.state, LmState.unavailable);
      lm.update(valid: true, houseA: 5, now: ms(60000));
      expect(lm.state, LmState.ok);
    });

    test('OK → PAUSED after 5 consecutive valid windows over the limit; invalid windows neither count nor reset', () {
      final lm = LoadManager();
      for (var t = 0; t <= 60000; t += 250) {
        lm.update(valid: true, houseA: 5, now: ms(t));
      }
      var t = 61000;
      for (var k = 0; k < 4; k++) {
        lm.update(valid: true, houseA: 45, now: ms(t += 250));
      }
      lm.update(valid: false, houseA: 0, now: ms(t += 250));
      expect(lm.state, LmState.ok);
      lm.update(valid: true, houseA: 45, now: ms(t += 250));
      expect(lm.state, LmState.paused);
      expect(lm.config.resumeBelowA, 20);
    });

    test('8 invalid windows → UNAVAILABLE; automatic resume waits for the min switch interval', () {
      final lm = LoadManager();
      for (var t = 0; t <= 60000; t += 250) {
        lm.update(valid: true, houseA: 5, now: ms(t));
      }
      lm.noteSwitch(ms(60000));
      expect(lm.autoResumeAllowed(ms(100000)), isFalse);
      expect(lm.autoResumeAllowed(ms(180000)), isTrue);
      for (var k = 1; k <= 8; k++) {
        lm.update(valid: false, houseA: 0, now: ms(60000 + k * 250));
      }
      expect(lm.state, LmState.unavailable);
    });
  });
}
