// Goal → charging plans, computed by the Digital Twin (deterministic).
//
// A plan is only: a start time, a stop condition (target grid kWh reached, or
// a stop time) and the current the user sets BY HAND on the portable charger.
// Every number comes from the Twin forecast (twin/session_forecast.dart), the
// shared math (domain/charging_math.dart), the tariff (models/tariff.dart) and
// the firmware's load-management thresholds (domain/load_manager.dart).
// The AI never produces any of these numbers.
//
// Pure Dart: no Flutter, no services, no Simulator.

import 'dart:math' as math;

import '../domain/charging_math.dart';
import '../domain/load_manager.dart';
import '../models/tariff.dart';
import '../twin/session_forecast.dart';
import 'goal.dart';

/// Everything the plan depends on besides the user's goal. Shown to the user.
class PlanContext {
  const PlanContext({
    required this.now,
    required this.currentChargerSettingA,
    required this.tariff,
    required this.monthToDateKwh,
    required this.houseBaseA,
    this.billingStartDay = 1,
    this.nominalVoltageV = 230,
    this.assumptions = const ChargingAssumptions(),
    this.houseLimitA = 40,
    this.houseProfileLabel = 'house load profile',
    this.monthToDateLabel = 'household kWh this billing month',
  });

  final DateTime now;

  /// What the portable charger is set to now (used when the user names none).
  final double currentChargerSettingA;
  final ElectricityTariff tariff;

  /// Household kWh in the current billing month before the session.
  final double monthToDateKwh;
  final int billingStartDay;
  final double nominalVoltageV;
  final ChargingAssumptions assumptions;

  /// House main limit for load management and the house base load (without
  /// the EV) at a local time — from the Simulator's profile, not measured.
  final double houseLimitA;
  final double Function(DateTime) houseBaseA;
  final String houseProfileLabel;
  final String monthToDateLabel;
}

enum PlanKind {
  /// Start now.
  now,

  /// Start at the user's later time (compare_plans).
  later,

  /// Alternative: start earlier than the requested later start.
  earlierStart,

  /// Alternative: set a higher current on the portable charger (by hand).
  higherSetting,

  /// Alternative: lower target reachable before the deadline.
  lowerTarget,
}

enum PauseRisk { none, possible, likely }

/// How the session ends: when the grid energy is reached, or at the stop
/// time (the deadline), whichever comes first.
class StopCondition {
  const StopCondition(this.acWh, {this.at});
  final double acWh;
  final DateTime? at;
}

class PlanOption {
  const PlanOption({
    required this.id,
    required this.kind,
    required this.start,
    required this.chargerSettingA,
    required this.stop,
    required this.acWh,
    required this.batteryWh,
    required this.powerW,
    required this.duration,
    required this.completion,
    required this.expectedPause,
    required this.pauseCount,
    required this.firstPauseAt,
    required this.completionWithPauses,
    required this.pauseRisk,
    required this.peakHouseA,
    required this.costEgp,
    required this.monthToDateAtStart,
    required this.newBillingPeriod,
    required this.tiersCrossed,
    required this.meetsDeadline,
    required this.meetsDeadlineNominal,
    required this.targetSocPct,
    required this.endSocEstimatePct,
    required this.forecast,
    required this.assumptions,
  });

  final String id;
  final PlanKind kind;
  final DateTime start;

  /// Current to set BY HAND on the portable charger.
  final double chargerSettingA;
  final StopCondition stop;

  /// Grid (AC) energy of the session and the estimated energy into the battery.
  final double acWh;
  final double batteryWh;
  final double powerW;

  /// Nominal (no pauses).
  final Duration duration;
  final DateTime completion;

  /// With projected house-load pauses (firmware load-management rules).
  final Duration expectedPause;
  final int pauseCount;
  final DateTime? firstPauseAt;
  final DateTime completionWithPauses;
  final PauseRisk pauseRisk;
  final double peakHouseA;

  /// bill(month-to-date + session) − bill(month-to-date).
  final double costEgp;
  final double monthToDateAtStart;

  /// The start falls in a later billing month than now.
  final bool newBillingPeriod;
  final List<double> tiersCrossed;

  /// null when there is no deadline.
  final bool? meetsDeadline;
  final bool? meetsDeadlineNominal;

  /// SoC goal (null in kWh mode) and the resulting SoC ESTIMATE.
  final double? targetSocPct;
  final double? endSocEstimatePct;
  final SessionForecast forecast;
  final List<String> assumptions;

  bool get feasible => meetsDeadline ?? true;

  /// Identity of the numbers the user approves (approval is bound to it).
  String get fingerprint => [
        id, start.toIso8601String(), chargerSettingA, acWh.toStringAsFixed(1),
        stop.at?.toIso8601String() ?? '', costEgp.toStringAsFixed(2), monthToDateAtStart,
      ].join('|');
}

class PlanResult {
  const PlanResult({
    required this.goal,
    required this.requiredAcWh,
    required this.options,
    required this.recommendedId,
    required this.deadline,
    required this.context,
    required this.notes,
  });

  final GoalDraft goal;
  final double requiredAcWh;
  final List<PlanOption> options;
  final String? recommendedId;
  final DateTime? deadline;
  final PlanContext context;

  /// Facts the explanation must mention (cost equality, month boundary, …).
  final List<PlanNote> notes;

  PlanOption? option(String id) {
    for (final o in options) {
      if (o.id == id) return o;
    }
    return null;
  }

  PlanOption? get primary => options.isEmpty ? null : options.first;

  /// Does any plan reach the FULL target in time?
  bool get targetFeasible => options.any((o) =>
      o.feasible && (o.kind == PlanKind.now || o.kind == PlanKind.later || o.kind == PlanKind.earlierStart) && o.acWh >= requiredAcWh - 0.5);

  List<PlanOption> get alternatives =>
      options.where((o) => o.kind == PlanKind.higherSetting || o.kind == PlanKind.lowerTarget || o.kind == PlanKind.earlierStart).toList();
}

enum PlanNoteKind { sameCost, costDiffersNewMonth, costDiffersTier, tierCrossing, pauseBreaksDeadline, earlierStartInPast }

class PlanNote {
  const PlanNote(this.kind, {this.a, this.b, this.value, this.time});
  final PlanNoteKind kind;
  final String? a;
  final String? b;
  final double? value;
  final DateTime? time;
}

/// Grid energy for a SoC goal: (target − current) / 100 × capacity / efficiency.
double requiredAcWh(GoalDraft g, ChargingAssumptions a) {
  if (g.targetSocPct == null && g.targetKwh != null) return g.targetKwh! * 1000;
  final batteryWh = (g.targetSocPct! - g.currentSocPct!) / 100 * g.batteryCapacityKwh! * 1000;
  return ChargingMath.acWhForBattery(batteryWh, a.chargerEfficiency);
}

/// Start of the billing period that contains [t].
DateTime billingPeriodStart(DateTime t, int startDay) {
  final d = startDay.clamp(1, 28);
  return t.day >= d ? DateTime(t.year, t.month, d) : DateTime(t.year, t.month - 1, d);
}

class _PauseProjection {
  const _PauseProjection(this.completion, this.paused, this.count, this.first, this.peakHouseA, this.deliveredWh);
  final DateTime completion;
  final Duration paused;
  final int count;
  final DateTime? first;
  final double peakHouseA;
  final double deliveredWh;
}

/// Minute-by-minute projection of the firmware load manager over the
/// session: pause when house (incl. EV) exceeds the limit, resume when the
/// house base load falls below limit − 16 A − 4 A. Deterministic.
_PauseProjection _projectPauses(PlanContext c, DateTime start, double powerW, double settingA, double targetWh, {DateTime? until}) {
  final lm = LmConfig(limitA: c.houseLimitA);
  const step = Duration(minutes: 1);
  final whPerStep = ChargingMath.energyWh(powerW, step);
  var t = start;
  var wh = 0.0;
  var paused = false;
  var pausedFor = Duration.zero;
  var count = 0;
  DateTime? first;
  var peak = 0.0;
  final hardStop = until ?? start.add(const Duration(hours: 72));
  while (wh < targetWh - 1e-9 && t.isBefore(hardStop)) {
    final house = c.houseBaseA(t);
    if (!paused && house + settingA > lm.limitA) {
      paused = true;
      count++;
      first ??= t;
    } else if (paused && house < lm.resumeBelowA) {
      paused = false;
    }
    if (!paused) peak = math.max(peak, house + settingA);
    if (paused) {
      pausedFor += step;
      t = t.add(step);
      continue;
    }
    final need = targetWh - wh;
    if (need < whPerStep) {
      t = t.add(Duration(microseconds: (step.inMicroseconds * need / whPerStep).round()));
      wh = targetWh;
      break;
    }
    wh += whPerStep;
    t = t.add(step);
  }
  return _PauseProjection(t, pausedFor, count, first, peak, wh);
}

class _Builder {
  _Builder(this.goal, this.c, this.deadline);
  final GoalDraft goal;
  final PlanContext c;
  final DateTime? deadline;

  PlanOption build(String id, PlanKind kind, DateTime start, double settingA, double acWh, {double? targetSocPct}) {
    final periodNow = billingPeriodStart(c.now, c.billingStartDay);
    final periodStart = billingPeriodStart(start, c.billingStartDay);
    final newPeriod = periodStart.isAfter(periodNow);
    // A later billing month starts again from 0 kWh (house use in the new
    // month before the start is unknown → assumed 0, stated).
    final mtd = newPeriod ? 0.0 : c.monthToDateKwh;
    final f = forecastSession(SessionForecastInput(
      startTime: start,
      chargerSettingA: settingA,
      voltageV: c.nominalVoltageV,
      assumptions: c.assumptions,
      monthToDateKwh: mtd,
      tariff: c.tariff,
      targetAcWh: acWh,
    ));
    final pp = _projectPauses(c, start, f.powerW, settingA, acWh);
    final margin = LmConfig(limitA: c.houseLimitA).marginA;
    final risk = pp.count > 0
        ? PauseRisk.likely
        : (pp.peakHouseA > c.houseLimitA - margin ? PauseRisk.possible : PauseRisk.none);
    final cap = goal.batteryCapacityKwh, cur = goal.currentSocPct;
    final endSoc = cap != null && cur != null
        ? cur + ChargingMath.batteryWh(acWh, c.assumptions.chargerEfficiency) / 1000 / cap * 100
        : null;
    return PlanOption(
      id: id,
      kind: kind,
      start: start,
      chargerSettingA: settingA,
      stop: StopCondition(acWh, at: deadline),
      acWh: acWh,
      batteryWh: f.batteryWh!,
      powerW: f.powerW,
      duration: f.duration!,
      completion: f.completion!,
      expectedPause: pp.paused,
      pauseCount: pp.count,
      firstPauseAt: pp.first,
      completionWithPauses: pp.completion,
      pauseRisk: risk,
      peakHouseA: pp.peakHouseA,
      costEgp: f.costEgp!,
      monthToDateAtStart: mtd,
      newBillingPeriod: newPeriod,
      tiersCrossed: ChargingMath.tiersCrossed(c.tariff, mtd, mtd + acWh / 1000),
      meetsDeadline: deadline == null ? null : !pp.completion.isAfter(deadline!),
      meetsDeadlineNominal: deadline == null ? null : !f.completion!.isAfter(deadline!),
      targetSocPct: goal.kwhMode ? null : targetSocPct ?? goal.targetSocPct,
      endSocEstimatePct: endSoc == null ? null : math.min(100, endSoc),
      forecast: f,
      assumptions: [
        ...f.assumptions.where((a) => !a.startsWith('No house-load pauses')),
        'House load: ${c.houseProfileLabel} (simulated profile, not measured); load-management limit '
            '${c.houseLimitA.toStringAsFixed(0)} A, firmware pause/resume rules.',
        'Month-to-date: ${mtd.toStringAsFixed(0)} kWh (${newPeriod ? 'new billing month, house use before the start assumed 0' : c.monthToDateLabel}).',
        if (endSoc != null) 'Resulting SoC is ≈ approximate: it drifts with efficiency, taper and temperature; the box cannot read the battery.',
      ],
    );
  }

  /// Highest grid energy deliverable from [start] until the deadline (with pauses).
  double deliverableBy(DateTime start, double settingA) {
    final p = ChargingMath.activePowerW(c.nominalVoltageV, settingA, c.assumptions.powerFactor);
    return _projectPauses(c, start, p, settingA, double.infinity, until: deadline).deliveredWh;
  }
}

/// Deterministic plans for a complete, valid goal (see [checkGoal]).
/// [compare]: also plan the later start (compare_plans).
PlanResult planCharging(GoalDraft goal, PlanContext c, {bool compare = false}) {
  final deadline = goal.noDeadline ? null : goal.deadline;
  final b = _Builder(goal, c, deadline);
  final setting = ChargerSetting.clamp(goal.chargerSettingA ?? c.currentChargerSettingA);
  final need = requiredAcWh(goal, c.assumptions);
  final options = <PlanOption>[b.build('NOW', PlanKind.now, c.now, setting, need)];
  if (compare && goal.compareStart != null) {
    options.add(b.build('LATER', PlanKind.later, goal.compareStart!, setting, need));
  }
  final notes = <PlanNote>[];

  // Cost now vs later: identical unless the billing month (or the month-to-date) differs.
  if (options.length == 2) {
    final n = options[0], l = options[1];
    if ((n.costEgp - l.costEgp).abs() < 0.005) {
      notes.add(PlanNote(PlanNoteKind.sameCost, value: n.costEgp));
    } else if (l.newBillingPeriod != n.newBillingPeriod) {
      notes.add(PlanNote(PlanNoteKind.costDiffersNewMonth, value: l.costEgp - n.costEgp, time: billingPeriodStart(l.start, c.billingStartDay)));
    } else {
      notes.add(PlanNote(PlanNoteKind.costDiffersTier, value: l.costEgp - n.costEgp));
    }
  }
  for (final o in options) {
    for (final t in o.tiersCrossed) {
      notes.add(PlanNote(PlanNoteKind.tierCrossing, a: o.id, value: t));
    }
    if (o.meetsDeadlineNominal == true && o.meetsDeadline == false) notes.add(PlanNote(PlanNoteKind.pauseBreaksDeadline, a: o.id));
  }

  // Infeasible → alternatives (all computed, all selectable).
  if (deadline != null && options.every((o) => !o.feasible)) {
    // Even starting now fails → the start that would have worked is in the past.
    final now = options.first;
    notes.add(PlanNote(PlanNoteKind.earlierStartInPast, time: deadline.subtract(now.completionWithPauses.difference(now.start))));
    if (setting < ChargerSetting.designMaxA) {
      options.add(b.build('HIGHER_SETTING', PlanKind.higherSetting, c.now, ChargerSetting.designMaxA, need));
    }
    final reach = b.deliverableBy(c.now, setting);
    if (reach > 1) {
      if (goal.kwhMode) {
        final kwh = (reach / 100).floorToDouble() / 10; // 0.1 kWh steps, rounded down
        if (kwh >= 0.1) options.add(b.build('LOWER_TARGET', PlanKind.lowerTarget, c.now, setting, kwh * 1000));
      } else {
        final cur = goal.currentSocPct!, cap = goal.batteryCapacityKwh!;
        final maxSoc = (cur + ChargingMath.batteryWh(reach, c.assumptions.chargerEfficiency) / 1000 / cap * 100).floorToDouble();
        if (maxSoc > cur) {
          final acWh = ChargingMath.acWhForBattery((maxSoc - cur) / 100 * cap * 1000, c.assumptions.chargerEfficiency);
          options.add(b.build('LOWER_TARGET', PlanKind.lowerTarget, c.now, setting, acWh, targetSocPct: maxSoc));
        }
      }
    }
  } else if (deadline != null && options.any((o) => o.kind == PlanKind.later && !o.feasible) && options.first.feasible) {
    // The later start misses the deadline but now works → "start earlier".
    final later = options.firstWhere((o) => o.kind == PlanKind.later);
    final latestStart = deadline.subtract(later.completionWithPauses.difference(later.start));
    final slot = DateTime(latestStart.year, latestStart.month, latestStart.day, latestStart.hour, latestStart.minute - latestStart.minute % 5);
    if (slot.isAfter(c.now)) {
      final e = b.build('EARLIER_START', PlanKind.earlierStart, slot, setting, need);
      if (e.feasible) options.add(e);
    }
  }

  // Recommendation: a feasible full-target plan with the earliest completion.
  // The tariff has no time-of-use pricing, so a later start never saves money.
  final full = options.where((o) => o.feasible && o.acWh >= need - 0.5).toList()
    ..sort((a, x) => a.completionWithPauses.compareTo(x.completionWithPauses));
  return PlanResult(
    goal: goal,
    requiredAcWh: need,
    options: options,
    recommendedId: full.isEmpty ? null : full.first.id,
    deadline: deadline,
    context: c,
    notes: notes,
  );
}
