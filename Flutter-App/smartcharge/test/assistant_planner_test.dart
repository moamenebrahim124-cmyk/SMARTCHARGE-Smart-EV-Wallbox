// Run 2 — goal validation and Digital Twin planning (deterministic, no AI).

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/assistant/assistant_intent.dart';
import 'package:smartcharge/assistant/charging_planner.dart';
import 'package:smartcharge/assistant/goal.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/domain/charging_math.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/twin/session_forecast.dart';

final now = DateTime(2026, 10, 26, 21, 0);
const tariff = ElectricityTariff.egyptResidential2026;

PlanContext ctx({DateTime? at, double mtd = 180, HouseProfile house = HouseProfile.quiet, int billingDay = 1, double setting = 16}) =>
    planContextFor(SimConfig(houseProfile: house, monthToDateHouseKwh: mtd),
        now: at ?? now, currentChargerSettingA: setting, tariff: tariff, billingStartDay: billingDay);

const p16 = 230 * 16 * 0.98; // W

void main() {
  group('goal validation (same for chat and manual form)', () {
    test('SoC goal needs current %, target % and capacity; deadline for set_goal', () {
      final c = checkGoal(const GoalDraft(targetSocPct: 80), AssistantIntentKind.setGoal, now);
      expect(c.missing, [GoalField.currentSocPct, GoalField.batteryCapacityKwh, GoalField.deadline]);
      expect(c.nextQuestions, hasLength(2), reason: 'one or two questions at a time');
      expect(checkGoal(const GoalDraft(), AssistantIntentKind.setGoal, now).missing.first, GoalField.targetSocPct);
    });

    test('kWh goal needs no SoC or capacity; estimate_cost needs no deadline', () {
      final c = checkGoal(const GoalDraft(targetKwh: 12), AssistantIntentKind.estimateCost, now);
      expect(c.complete, isTrue);
      expect(checkGoal(const GoalDraft(targetKwh: 12, noDeadline: true), AssistantIntentKind.setGoal, now).complete, isTrue);
      expect(checkGoal(const GoalDraft(targetKwh: 12), AssistantIntentKind.comparePlans, now).missing, [GoalField.compareStart]);
    });

    test('out-of-range values: SoC 0–100, capacity 5–200, kWh 0.1–200, charger ≤ 20 A', () {
      final c = checkGoal(
          GoalDraft(currentSocPct: -5, targetSocPct: 120, batteryCapacityKwh: 300, chargerSettingA: 32, deadline: now.add(const Duration(hours: 9))),
          AssistantIntentKind.setGoal,
          now);
      expect(c.errors.map((e) => (e.field, e.code)), [
        (GoalField.currentSocPct, GoalErrorCode.outOfRange),
        (GoalField.targetSocPct, GoalErrorCode.outOfRange),
        (GoalField.batteryCapacityKwh, GoalErrorCode.outOfRange),
        (GoalField.chargerSettingA, GoalErrorCode.outOfRange),
      ]);
      expect(checkGoal(const GoalDraft(targetKwh: 0), AssistantIntentKind.estimateCost, now).errors.single.field, GoalField.targetKwh);
      expect(checkGoal(const GoalDraft(targetKwh: 10, chargerSettingA: 20), AssistantIntentKind.estimateCost, now).errors, isEmpty);
      expect(checkGoal(const GoalDraft(targetKwh: 10, chargerSettingA: 20.5), AssistantIntentKind.estimateCost, now).errors.single.field,
          GoalField.chargerSettingA);
    });

    test('contradictory values: target ≤ current, past deadline, SoC vs kWh mismatch, later start after deadline', () {
      List<GoalErrorCode> codes(GoalDraft g, [AssistantIntentKind k = AssistantIntentKind.setGoal]) =>
          checkGoal(g, k, now).errors.map((e) => e.code).toList();
      expect(codes(GoalDraft(currentSocPct: 80, targetSocPct: 60, batteryCapacityKwh: 60, deadline: now.add(const Duration(hours: 2)))),
          [GoalErrorCode.targetNotAboveCurrent]);
      expect(codes(GoalDraft(currentSocPct: 50, targetSocPct: 50, batteryCapacityKwh: 60, noDeadline: true)), [GoalErrorCode.targetNotAboveCurrent]);
      expect(codes(GoalDraft(targetKwh: 10, deadline: now.subtract(const Duration(minutes: 1)))), [GoalErrorCode.deadlinePassed]);
      // 40 → 80 % of 60 kWh = 26.7 kWh at the wall, but the user also said 5 kWh.
      expect(codes(const GoalDraft(currentSocPct: 40, targetSocPct: 80, batteryCapacityKwh: 60, targetKwh: 5, noDeadline: true)),
          [GoalErrorCode.contradictory]);
      expect(codes(const GoalDraft(currentSocPct: 40, targetSocPct: 80, batteryCapacityKwh: 60, targetKwh: 26.5, noDeadline: true)), isEmpty);
      expect(
          codes(GoalDraft(targetKwh: 10, deadline: now.add(const Duration(hours: 2)), compareStart: now.add(const Duration(hours: 3))),
              AssistantIntentKind.comparePlans),
          [GoalErrorCode.contradictory]);
    });

    test('clock times: next occurrence, today/tomorrow, AM/PM ambiguity asks, past rejected', () {
      expect(resolveClock('07:00', 'unspecified', now).time, DateTime(2026, 10, 27, 7));
      expect(resolveClock('23:30', 'unspecified', now).time, DateTime(2026, 10, 26, 23, 30));
      expect(resolveClock('07:00', 'tomorrow', now).time, DateTime(2026, 10, 27, 7));
      expect(resolveClock('07:00', 'today', now).error, GoalErrorCode.deadlinePassed);
      final amb = resolveClock('07:00', 'unspecified', now, ambiguous: true);
      expect(amb.time, isNull);
      expect(amb.options, [DateTime(2026, 10, 27, 7), DateTime(2026, 10, 27, 19)]);
      expect(resolveClock('11:00', 'today', now, ambiguous: true).time, DateTime(2026, 10, 26, 23), reason: 'only 23:00 is still ahead');
    });
  });

  group('Digital Twin plans', () {
    test('energy = (target − current)/100 × capacity / efficiency; duration and completion from the Twin forecast', () {
      final g = GoalDraft(currentSocPct: 40, targetSocPct: 80, batteryCapacityKwh: 60, deadline: DateTime(2026, 10, 27, 7));
      final r = planCharging(g, ctx());
      final o = r.primary!;
      expect(r.requiredAcWh, closeTo(0.4 * 60000 / 0.9, 1e-6));
      final f = forecastSession(SessionForecastInput(
          startTime: now, chargerSettingA: 16, voltageV: 230, assumptions: const ChargingAssumptions(), monthToDateKwh: 180, tariff: tariff, targetAcWh: r.requiredAcWh));
      expect(o.powerW, closeTo(p16, 1e-9));
      expect(o.duration, f.duration);
      expect(o.completion, f.completion);
      expect(o.costEgp, closeTo(tariff.sessionCost(monthToDateKwh: 180, sessionKwh: r.requiredAcWh / 1000), 1e-9));
      expect(o.batteryWh, closeTo(24000, 1e-6));
      expect(o.endSocEstimatePct, closeTo(80, 1e-9));
      expect(o.feasible, isTrue);
      expect(o.pauseRisk, PauseRisk.none);
      expect(o.chargerSettingA, 16, reason: 'the current charger setting, set by hand');
      expect(o.stop.acWh, r.requiredAcWh);
      expect(o.stop.at, DateTime(2026, 10, 27, 7), reason: 'stop at the energy or the deadline, whichever first');
      expect(r.recommendedId, 'NOW');
      expect(o.assumptions.join(' '), contains('≈ approximate')); // Run 7 label (was ESTIMATE)
      expect(o.assumptions.join(' '), contains('efficiency grid → battery 90 %'));
    });

    test('infeasible goal: alternatives — higher manual setting and the highest reachable target', () {
      final dl = DateTime(2026, 10, 27, 7);
      final r = planCharging(GoalDraft(currentSocPct: 20, targetSocPct: 90, batteryCapacityKwh: 75, deadline: dl), ctx());
      expect(r.primary!.feasible, isFalse);
      expect(r.targetFeasible, isFalse);
      expect(r.recommendedId, isNull);
      final higher = r.option('HIGHER_SETTING')!;
      expect(higher.chargerSettingA, 20);
      expect(higher.powerW, closeTo(230 * 20 * 0.98, 1e-9));
      expect(higher.feasible, isFalse, reason: '58.3 kWh at 4.5 kW still takes ~13 h');
      final lower = r.option('LOWER_TARGET')!;
      // 10 h × 3606.4 W = 36.06 kWh → ×0.9 / 75 kWh = +43.3 % → 63 % (rounded down)
      expect(lower.targetSocPct, 63);
      expect(lower.feasible, isTrue);
      expect(lower.completion.isAfter(dl), isFalse);
      expect(r.notes.map((n) => n.kind), contains(PlanNoteKind.earlierStartInPast));
    });

    test('kWh goal infeasible → lower kWh alternative', () {
      final r = planCharging(GoalDraft(targetKwh: 20, deadline: DateTime(2026, 10, 26, 23)), ctx());
      expect(r.primary!.feasible, isFalse);
      final lower = r.option('LOWER_TARGET')!;
      expect(lower.acWh, 7200, reason: '2 h × 3.606 kW = 7.21 kWh → 7.2 kWh');
      expect(lower.feasible, isTrue);
      expect(lower.endSocEstimatePct, isNull, reason: 'no SoC without the user\'s battery data');
    });

    test('later start misses the deadline but now works → computed "start earlier" option', () {
      final g = GoalDraft(targetKwh: 20, deadline: DateTime(2026, 10, 27, 7), compareStart: DateTime(2026, 10, 27, 3));
      final r = planCharging(g, ctx(), compare: true);
      expect(r.option('NOW')!.feasible, isTrue);
      expect(r.option('LATER')!.feasible, isFalse);
      final e = r.option('EARLIER_START')!;
      expect(e.feasible, isTrue);
      expect(e.start.isBefore(DateTime(2026, 10, 27, 3)), isTrue);
      expect(e.start.minute % 5, 0);
    });

    test('house-load pause risk from the firmware load-manager rules', () {
      // Evening peak: house 26 A until 23:00 → 26 + 16 > 40 A → paused until the house falls below 40 − 16 − 4 A.
      final r = planCharging(const GoalDraft(targetKwh: 10, noDeadline: true), ctx(house: HouseProfile.eveningPeak));
      final o = r.primary!;
      expect(o.pauseRisk, PauseRisk.likely);
      expect(o.pauseCount, 1);
      expect(o.firstPauseAt, now);
      expect(o.expectedPause, const Duration(hours: 2));
      expect(o.completionWithPauses, o.completion.add(const Duration(hours: 2)));
      final typical = planCharging(const GoalDraft(targetKwh: 10, noDeadline: true), ctx(house: HouseProfile.typical)).primary!;
      expect(typical.pauseRisk, PauseRisk.none, reason: '12 A + 16 A = 28 A < 36 A');
      // A deadline met nominally but missed with pauses is flagged.
      final r2 = planCharging(GoalDraft(targetKwh: 10, deadline: DateTime(2026, 10, 27, 0, 30)), ctx(house: HouseProfile.eveningPeak));
      expect(r2.primary!.meetsDeadlineNominal, isTrue);
      expect(r2.primary!.meetsDeadline, isFalse);
      expect(r2.notes.map((n) => n.kind), contains(PlanNoteKind.pauseBreaksDeadline));
    });
  });

  group('cost: tiered by monthly kWh, no time-of-use', () {
    test('tier crossing: bill(with) − bill(without) and the crossed limit is reported', () {
      final r = planCharging(const GoalDraft(targetKwh: 26, noDeadline: true), ctx(mtd: 190));
      final o = r.primary!;
      expect(o.tiersCrossed, [200]);
      expect(o.costEgp, closeTo(tariff.bill(216) - tariff.bill(190), 1e-9));
      expect(o.costEgp, greaterThan(26 * tariff.marginalRate(190)), reason: 'crossing re-prices the month');
      expect(r.notes.where((n) => n.kind == PlanNoteKind.tierCrossing).single.value, 200);
    });

    test('now vs later on the same day → identical cost', () {
      final g = GoalDraft(currentSocPct: 40, targetSocPct: 80, batteryCapacityKwh: 60, deadline: DateTime(2026, 10, 27, 7), compareStart: DateTime(2026, 10, 26, 23));
      final r = planCharging(g, ctx(mtd: 190), compare: true);
      expect(r.option('NOW')!.costEgp, r.option('LATER')!.costEgp);
      expect(r.notes.first.kind, PlanNoteKind.sameCost);
      expect(r.recommendedId, 'NOW', reason: 'earliest completion; later saves nothing');
    });

    test('only a billing-month boundary changes the cost of a later start', () {
      final eom = DateTime(2026, 10, 31, 21);
      final g = GoalDraft(targetKwh: 30, noDeadline: true, compareStart: DateTime(2026, 11, 1, 1));
      final r = planCharging(g, ctx(at: eom, mtd: 340), compare: true);
      final n = r.option('NOW')!, l = r.option('LATER')!;
      expect(n.newBillingPeriod, isFalse);
      expect(l.newBillingPeriod, isTrue);
      expect(l.monthToDateAtStart, 0);
      expect(n.costEgp, closeTo(tariff.sessionCost(monthToDateKwh: 340, sessionKwh: 30), 1e-9));
      expect(l.costEgp, closeTo(tariff.sessionCost(monthToDateKwh: 0, sessionKwh: 30), 1e-9));
      expect(r.notes.first.kind, PlanNoteKind.costDiffersNewMonth);
      // With billing day 5, 1 November is still the same billing month → same cost.
      final same = planCharging(g, ctx(at: eom, mtd: 340, billingDay: 5), compare: true);
      expect(same.option('NOW')!.costEgp, same.option('LATER')!.costEgp);
    });
  });

  test('Simulator scenario for a plan uses the same inputs as the Twin prediction', () {
    final g = GoalDraft(currentSocPct: 40, targetSocPct: 80, batteryCapacityKwh: 60, deadline: DateTime(2026, 10, 27, 7));
    final r = planCharging(g, ctx());
    final cfg = simConfigForPlan(r.primary!, r, const SimConfig(houseProfile: HouseProfile.quiet));
    expect(cfg.targetAcWh, closeTo(r.requiredAcWh, 1e-6));
    expect(cfg.chargerSettingA, 16);
    expect(cfg.monthToDateHouseKwh, 180);
    expect((cfg.startDate, cfg.startHour, cfg.startMinute), (now, 21, 0));
    expect(cfg.schedule.single.kind, SimActionKind.stopSession);
    expect(cfg.schedule.single.at, const Duration(hours: 10));
    expect(presetFor(SimEventRequest.housePeakLoad), SimPreset.housePeak);
    expect(SimEventRequest.values.map(presetFor).toSet(), hasLength(5));
  });
}
