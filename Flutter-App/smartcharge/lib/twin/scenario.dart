// What-If Lab scenario model — pure Dart (no Flutter), so it is unit-testable.
//
// A scenario = user inputs + context observed from the wallbox. `evaluate`
// resolves it into a TwinInput (listing anything missing instead of filling
// gaps), runs the deterministic twin and a one-at-a-time sensitivity analysis.

import 'dart:math' as math;

import 'twin_engine.dart';

const assumedChargingEfficiencyPct = 90.0;

enum PowerSource { measured, history, manual }

/// Everything the user can change in the lab.
class ScenarioInputs {
  const ScenarioInputs({
    this.capacityKwh,
    this.startSocPct,
    this.targetSocPct,
    this.efficiencyPct,
    this.powerSource = PowerSource.measured,
    this.manualPowerKw,
    this.departureMin,
    this.window,
  });

  final double? capacityKwh;
  final double? startSocPct;
  final double? targetSocPct;

  /// Null → the 90 % default is used and labelled as an assumption.
  final double? efficiencyPct;
  final PowerSource powerSource;
  final double? manualPowerKw;

  /// Local departure time (minute of day); null → no deadline.
  final int? departureMin;
  final TwinWindow? window;

  ScenarioInputs copyWith({
    double? Function()? capacityKwh,
    double? Function()? startSocPct,
    double? Function()? targetSocPct,
    double? Function()? efficiencyPct,
    PowerSource? powerSource,
    double? Function()? manualPowerKw,
    int? Function()? departureMin,
    TwinWindow? Function()? window,
  }) =>
      ScenarioInputs(
        capacityKwh: capacityKwh == null ? this.capacityKwh : capacityKwh(),
        startSocPct: startSocPct == null ? this.startSocPct : startSocPct(),
        targetSocPct: targetSocPct == null ? this.targetSocPct : targetSocPct(),
        efficiencyPct: efficiencyPct == null ? this.efficiencyPct : efficiencyPct(),
        powerSource: powerSource ?? this.powerSource,
        manualPowerKw: manualPowerKw == null ? this.manualPowerKw : manualPowerKw(),
        departureMin: departureMin == null ? this.departureMin : departureMin(),
        window: window == null ? this.window : window(),
      );

  @override
  bool operator ==(Object other) =>
      other is ScenarioInputs &&
      other.capacityKwh == capacityKwh &&
      other.startSocPct == startSocPct &&
      other.targetSocPct == targetSocPct &&
      other.efficiencyPct == efficiencyPct &&
      other.powerSource == powerSource &&
      other.manualPowerKw == manualPowerKw &&
      other.departureMin == departureMin &&
      other.window?.startMin == window?.startMin &&
      other.window?.endMin == window?.endMin;

  @override
  int get hashCode => Object.hash(capacityKwh, startSocPct, targetSocPct, efficiencyPct, powerSource, manualPowerKw, departureMin,
      window?.startMin, window?.endMin);
}

/// What the wallbox/app currently knows (all optional, each with its quality).
class ScenarioContext {
  const ScenarioContext({
    required this.nowMs,
    required this.tzOffsetMin,
    this.measuredPowerW,
    this.measuredBasis,
    this.historyPowerW,
    this.historyBasis,
    this.voltageV,
    this.chargerLimitA,
    this.tariff,
  });

  final int nowMs;
  final int tzOffsetMin;

  /// Live power while CHARGING (null otherwise), and its basis:
  /// MEASURED_REAL | MEASURED_UNVERIFIED | MEASURED_SIMULATED.
  final double? measuredPowerW;
  final String? measuredBasis;

  /// Average power of recent sessions; basis HISTORY | HISTORY_SIMULATED.
  final double? historyPowerW;
  final String? historyBasis;
  final double? voltageV;
  final double? chargerLimitA;
  final TwinTariff? tariff;
}

class Sensitivity {
  const Sensitivity(this.factor, this.change, this.deltaMinutes, {this.becomesInfeasible = false, this.becomesFeasible = false});

  /// e.g. 'Charging power', 'Target battery %'.
  final String factor;

  /// Human description of the perturbation, e.g. '−20 % (uncertainty)'.
  final String change;

  /// Completion shift in minutes (+ later), null when not comparable.
  final double? deltaMinutes;
  final bool becomesInfeasible;
  final bool becomesFeasible;
}

class ScenarioEvaluation {
  const ScenarioEvaluation({
    required this.missing,
    required this.errors,
    required this.assumptions,
    this.input,
    this.comparison,
    this.sensitivities = const [],
    this.powerBasis,
    this.efficiencyAssumed = false,
  });

  final List<String> missing;
  final List<String> errors;
  final List<String> assumptions;
  final TwinInput? input;
  final TwinComparison? comparison;
  final List<Sensitivity> sensitivities;
  final String? powerBasis;
  final bool efficiencyAssumed;

  bool get ready => input != null && comparison != null;
}

int nextLocalOccurrence(int minuteOfDay, int nowMs, int tzOffsetMin) {
  final localNow = nowMs + tzOffsetMin * 60000;
  final dayStart = (localNow ~/ 86400000) * 86400000;
  var t = dayStart + minuteOfDay * 60000;
  if (t <= localNow) t += 86400000;
  return t - tzOffsetMin * 60000;
}

ScenarioEvaluation evaluateScenario(ScenarioInputs s, ScenarioContext c) {
  final missing = <String>[];
  final errors = <String>[];
  final assumptions = <String>[];

  if (s.capacityKwh == null) missing.add('Battery capacity');
  if (s.startSocPct == null) missing.add('Starting battery %');
  if (s.targetSocPct == null) missing.add('Target battery %');
  if (s.startSocPct != null && s.targetSocPct != null && s.targetSocPct! <= s.startSocPct!) {
    errors.add('Target battery % must be above the starting %.');
  }
  final eff = s.efficiencyPct ?? assumedChargingEfficiencyPct;
  if (s.efficiencyPct == null) assumptions.add('Charging efficiency assumed ${eff.toStringAsFixed(0)} % (not entered).');
  assumptions.add('Battery % values are your inputs; the wallbox cannot read the vehicle.');

  double? powerW;
  String? basis;
  double uncertainty = 20;
  switch (s.powerSource) {
    case PowerSource.measured:
      powerW = c.measuredPowerW;
      basis = c.measuredBasis;
      if (powerW == null) missing.add('Charging power (no live charging measurement — use history or enter it)');
      if (basis == 'MEASURED_REAL') uncertainty = 5;
    case PowerSource.history:
      powerW = c.historyPowerW;
      basis = c.historyBasis;
      uncertainty = 25;
      if (powerW == null) missing.add('Charging power (no session history — enter it)');
    case PowerSource.manual:
      powerW = s.manualPowerKw == null ? null : s.manualPowerKw! * 1000;
      basis = 'USER';
      if (powerW == null) missing.add('Charging power');
  }

  if (missing.isNotEmpty || errors.isNotEmpty) {
    return ScenarioEvaluation(missing: missing, errors: errors, assumptions: assumptions, powerBasis: basis, efficiencyAssumed: s.efficiencyPct == null);
  }

  final targetWh = s.capacityKwh! * 1000 * (s.targetSocPct! - s.startSocPct!) / 100 / (eff / 100);
  final deadline = s.departureMin == null ? null : nextLocalOccurrence(s.departureMin!, c.nowMs, c.tzOffsetMin);
  if (c.voltageV == null) assumptions.add('No live voltage: the wallbox current limit cannot be checked against this power.');
  // Run 6 undervoltage policy: Egyptian evening 200–210 V charges normally; only
  // a sustained supply below 195 V (10 s) pauses charging (resume >= 200 V for 30 s).
  assumptions.add('Supply stays at or above 195 V: below 195 V for 10 s the wallbox pauses charging '
      '(resumes at ≥ 200 V for 30 s), which would lengthen the session.');
  final input = TwinInput(
    startMs: c.nowMs,
    tzOffsetMin: c.tzOffsetMin,
    powerW: powerW!,
    powerBasis: basis!,
    targetWh: targetWh,
    deadlineMs: deadline,
    strategy: TwinStrategy.now,
    window: s.window,
    tariff: c.tariff,
    voltageV: c.voltageV,
    chargerLimitA: c.chargerLimitA,
    uncertaintyPct: uncertainty,
  );
  final strategies = [TwinStrategy.now, if (s.window != null) TwinStrategy.window, TwinStrategy.cheapest];
  final cmp = compareStrategies(input, strategies);
  return ScenarioEvaluation(
    missing: const [],
    errors: const [],
    assumptions: assumptions,
    input: input,
    comparison: cmp,
    sensitivities: sensitivityOf(s, input, cmp.recommended ?? TwinStrategy.now, eff, uncertainty),
    powerBasis: basis,
    efficiencyAssumed: s.efficiencyPct == null,
  );
}

/// One-at-a-time perturbations of the chosen plan; sorted by impact.
List<Sensitivity> sensitivityOf(ScenarioInputs s, TwinInput input, TwinStrategy strategy, double eff, double uncertaintyPct) {
  final baseRun = simulatePlan(input.withStrategy(strategy));
  Sensitivity probe(String factor, String change, TwinInput alt) {
    final r = simulatePlan(alt.withStrategy(strategy));
    final d = (r.completionMs != null && baseRun.completionMs != null) ? (r.completionMs! - baseRun.completionMs!) / 60000 : null;
    return Sensitivity(factor, change, d,
        becomesInfeasible: baseRun.feasible && !r.feasible, becomesFeasible: !baseRun.feasible && r.feasible);
  }

  double wh({double? start, double? target, double? efficiency}) =>
      s.capacityKwh! * 1000 * ((target ?? s.targetSocPct!) - (start ?? s.startSocPct!)) / 100 / ((efficiency ?? eff) / 100);

  final out = <Sensitivity>[
    probe('Charging power', '−${uncertaintyPct.toStringAsFixed(0)} % (its uncertainty)',
        input.copyWith(powerW: input.powerW * (1 - uncertaintyPct / 100))),
    if (s.targetSocPct! + 5 <= 100) probe('Target battery %', '+5 points', input.copyWith(targetWh: wh(target: s.targetSocPct! + 5))),
    if (s.startSocPct! - 5 >= 0) probe('Starting battery %', '−5 points', input.copyWith(targetWh: wh(start: s.startSocPct! - 5))),
    if (eff - 5 >= 50) probe('Charging efficiency', '−5 points', input.copyWith(targetWh: wh(efficiency: eff - 5))),
  ];
  double score(Sensitivity x) => (x.becomesInfeasible || x.becomesFeasible) ? double.infinity : (x.deltaMinutes?.abs() ?? 0);
  out.sort((a, b) => score(b).compareTo(score(a)));
  return out;
}

/// Estimated battery % after [deliveredWh] at the wall.
double socAfter(ScenarioInputs s, double deliveredWh) {
  final eff = (s.efficiencyPct ?? assumedChargingEfficiencyPct) / 100;
  return math.min(100, s.startSocPct! + deliveredWh / 1000 * eff / s.capacityKwh! * 100);
}
