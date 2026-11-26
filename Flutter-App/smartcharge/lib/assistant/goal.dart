// Charging goal: what the user told us, and whether it is complete and valid.
//
// The SAME validation is used for AI-extracted goals and for the manual goal
// form (fallback when Gemini is unavailable). Only user-provided facts live in
// a [GoalDraft]; the box cannot read SoC, capacity or vehicle limits.
//
// Pure Dart: no Flutter, no services.

import '../domain/charging_math.dart';
import 'assistant_intent.dart';

/// Ranges for user-provided values (explicit units).
class GoalLimits {
  GoalLimits._();
  static const socMin = 0.0, socMax = 100.0;
  static const capacityMin = 5.0, capacityMax = 200.0;
  static const targetKwhMin = 0.1, targetKwhMax = 200.0;
  static const chargerMinA = 6.0, chargerMaxA = ChargerSetting.designMaxA;

  /// A SoC goal and a kWh goal that disagree by more than this are contradictory.
  static const contradictionPct = 10.0;
}

class GoalDraft {
  const GoalDraft({
    this.currentSocPct,
    this.targetSocPct,
    this.batteryCapacityKwh,
    this.targetKwh,
    this.deadline,
    this.noDeadline = false,
    this.chargerSettingA,
    this.compareStart,
  });

  final double? currentSocPct;
  final double? targetSocPct;
  final double? batteryCapacityKwh;

  /// Grid (AC) energy the user wants to add, if given directly.
  final double? targetKwh;
  final DateTime? deadline;
  final bool noDeadline;

  /// Manual setting on the portable charger (null = use the current one).
  final double? chargerSettingA;

  /// Later start to compare with "start now".
  final DateTime? compareStart;

  bool get isEmpty =>
      currentSocPct == null &&
      targetSocPct == null &&
      batteryCapacityKwh == null &&
      targetKwh == null &&
      deadline == null &&
      !noDeadline &&
      chargerSettingA == null &&
      compareStart == null;

  /// SoC mode needs current %, target % and capacity; kWh mode needs only kWh.
  bool get kwhMode => targetKwh != null && targetSocPct == null;

  GoalDraft copyWith({
    double? Function()? currentSocPct,
    double? Function()? targetSocPct,
    double? Function()? batteryCapacityKwh,
    double? Function()? targetKwh,
    DateTime? Function()? deadline,
    bool? noDeadline,
    double? Function()? chargerSettingA,
    DateTime? Function()? compareStart,
  }) =>
      GoalDraft(
        currentSocPct: currentSocPct != null ? currentSocPct() : this.currentSocPct,
        targetSocPct: targetSocPct != null ? targetSocPct() : this.targetSocPct,
        batteryCapacityKwh: batteryCapacityKwh != null ? batteryCapacityKwh() : this.batteryCapacityKwh,
        targetKwh: targetKwh != null ? targetKwh() : this.targetKwh,
        deadline: deadline != null ? deadline() : this.deadline,
        noDeadline: noDeadline ?? this.noDeadline,
        chargerSettingA: chargerSettingA != null ? chargerSettingA() : this.chargerSettingA,
        compareStart: compareStart != null ? compareStart() : this.compareStart,
      );
}

/// Why a goal cannot be planned as stated.
enum GoalErrorCode { outOfRange, targetNotAboveCurrent, deadlinePassed, contradictory, ambiguousTime, unverified }

class GoalError {
  const GoalError(this.field, this.code, {this.value, this.min, this.max, this.unit});
  final GoalField field;
  final GoalErrorCode code;
  final Object? value;
  final double? min;
  final double? max;
  final String? unit;
}

class GoalCheck {
  const GoalCheck({required this.errors, required this.missing});
  final List<GoalError> errors;

  /// Everything still missing, in the order the assistant asks for it.
  final List<GoalField> missing;
  bool get complete => errors.isEmpty && missing.isEmpty;

  /// Ask at most two things at a time.
  List<GoalField> get nextQuestions => missing.take(2).toList();
}

GoalError? _range(GoalField f, double? v, double lo, double hi, String unit) =>
    v != null && (v < lo || v > hi) ? GoalError(f, GoalErrorCode.outOfRange, value: v, min: lo, max: hi, unit: unit) : null;

/// Validate [g] for [kind] at [now]. Deterministic; no defaults are invented.
GoalCheck checkGoal(GoalDraft g, AssistantIntentKind kind, DateTime now) {
  final errors = <GoalError>[
    ?_range(GoalField.currentSocPct, g.currentSocPct, GoalLimits.socMin, GoalLimits.socMax, '%'),
    ?_range(GoalField.targetSocPct, g.targetSocPct, GoalLimits.socMin, GoalLimits.socMax, '%'),
    ?_range(GoalField.batteryCapacityKwh, g.batteryCapacityKwh, GoalLimits.capacityMin, GoalLimits.capacityMax, 'kWh'),
    ?_range(GoalField.targetKwh, g.targetKwh, GoalLimits.targetKwhMin, GoalLimits.targetKwhMax, 'kWh'),
    ?_range(GoalField.chargerSettingA, g.chargerSettingA, GoalLimits.chargerMinA, GoalLimits.chargerMaxA, 'A'),
  ];
  final cur = g.currentSocPct, tgt = g.targetSocPct;
  if (cur != null && tgt != null && errors.isEmpty && tgt <= cur) {
    errors.add(GoalError(GoalField.targetSocPct, GoalErrorCode.targetNotAboveCurrent, value: tgt, min: cur));
  }
  if (g.deadline != null && !g.deadline!.isAfter(now)) {
    errors.add(GoalError(GoalField.deadline, GoalErrorCode.deadlinePassed, value: g.deadline));
  }
  if (g.compareStart != null && !g.compareStart!.isAfter(now)) {
    errors.add(GoalError(GoalField.compareStart, GoalErrorCode.deadlinePassed, value: g.compareStart));
  }
  if (g.compareStart != null && g.deadline != null && !g.compareStart!.isBefore(g.deadline!)) {
    errors.add(GoalError(GoalField.compareStart, GoalErrorCode.contradictory, value: g.compareStart));
  }
  // Both a SoC goal and a kWh amount: they must agree (efficiency is an assumption).
  final cap = g.batteryCapacityKwh;
  if (errors.isEmpty && g.targetKwh != null && cur != null && tgt != null && cap != null) {
    final fromSoc = ChargingMath.acWhForBattery((tgt - cur) / 100 * cap * 1000, ChargingAssumptions.defaultEfficiency) / 1000;
    if ((fromSoc - g.targetKwh!).abs() / fromSoc * 100 > GoalLimits.contradictionPct) {
      errors.add(GoalError(GoalField.targetKwh, GoalErrorCode.contradictory, value: g.targetKwh, min: fromSoc));
    }
  }

  final missing = <GoalField>[];
  if (g.targetKwh == null) {
    if (tgt == null) missing.add(GoalField.targetSocPct);
    if (cur == null) missing.add(GoalField.currentSocPct);
    if (cap == null) missing.add(GoalField.batteryCapacityKwh);
  }
  final needsDeadline = kind == AssistantIntentKind.setGoal || kind == AssistantIntentKind.checkFeasibility;
  if (needsDeadline && g.deadline == null && !g.noDeadline) missing.add(GoalField.deadline);
  if (kind == AssistantIntentKind.comparePlans && g.compareStart == null) missing.add(GoalField.compareStart);
  return GoalCheck(errors: errors, missing: missing);
}

// ───────────────────────── Clock times ─────────────────────────

/// Result of turning "07:00 tomorrow" into an absolute local time.
class ClockResolution {
  const ClockResolution.at(DateTime this.time) : error = null, options = const [];
  const ClockResolution.ask(this.options) : time = null, error = null;
  const ClockResolution.invalid(GoalErrorCode this.error) : time = null, options = const [];
  final DateTime? time;
  final GoalErrorCode? error;

  /// Choices for an ambiguous hour (morning / evening).
  final List<DateTime> options;
}

DateTime _nextOccurrence(DateTime now, int h, int m) {
  final today = DateTime(now.year, now.month, now.day, h, m);
  return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, h, m);
}

/// Resolve a 24-hour [hhmm] with [day] (today | tomorrow | unspecified).
/// Ambiguous hours (could be AM or PM) return both options to ask about.
ClockResolution resolveClock(String hhmm, String day, DateTime now, {bool ambiguous = false}) {
  final h = int.parse(hhmm.substring(0, 2));
  final m = int.parse(hhmm.substring(3));
  DateTime at(int hour) => switch (day) {
        'today' => DateTime(now.year, now.month, now.day, hour, m),
        'tomorrow' => DateTime(now.year, now.month, now.day + 1, hour, m),
        _ => _nextOccurrence(now, hour, m),
      };
  if (ambiguous && h >= 1 && h <= 12) {
    final am = at(h % 12), pm = at(h % 12 + 12);
    final opts = [am, pm].where((t) => t.isAfter(now)).toList()..sort();
    if (opts.length > 1) return ClockResolution.ask(opts);
    if (opts.length == 1) return ClockResolution.at(opts.single);
    return const ClockResolution.invalid(GoalErrorCode.deadlinePassed);
  }
  final t = at(h);
  if (!t.isAfter(now)) return const ClockResolution.invalid(GoalErrorCode.deadlinePassed);
  return ClockResolution.at(t);
}
