// Deterministic insight cards for the What-If Lab. Every sentence is derived
// from the scenario inputs and the twin's computed results — no AI, no
// invented numbers. (AI explanations are a separate, labelled layer.)

import 'scenario.dart';
import 'twin_engine.dart';

enum InsightKind { preferable, constraint, uncertainty, whatIf, measurement }

class Insight {
  const Insight(this.kind, this.title, this.body);
  final InsightKind kind;
  final String title;
  final String body;
}

String planName(TwinStrategy s) => switch (s) {
      TwinStrategy.now => 'Start now',
      TwinStrategy.window => 'Time window',
      TwinStrategy.cheapest => 'Cheapest hours',
    };

String reasonText(TwinResult r) => switch (r.reason) {
      'NO_TIME_OF_USE_TARIFF' => 'Needs a time-of-use tariff. Your tariff is tiered by monthly consumption, so the hour of charging does not change the price.',
      'NO_DEADLINE' => 'Needs a departure time.',
      'NO_WINDOW' => 'Needs a charging window.',
      'TARGET_NOT_REACHED_BEFORE_DEADLINE' =>
        'Misses the target by ${((r.shortfallWh ?? 0) / 1000).toStringAsFixed(1)} kWh before the deadline.',
      'CONSTRAINT_VIOLATION' => r.violations.isNotEmpty ? r.violations.first : 'Violates a constraint.',
      'NO_POWER_ESTIMATE' => 'No charging power.',
      'NO_TARGET' => 'No energy to add.',
      'DEADLINE_IN_PAST' => 'The departure time has passed.',
      _ => r.reason ?? '',
    };

String _mins(double m) {
  final a = m.abs().round();
  return a >= 60 ? '${a ~/ 60} h ${(a % 60).toString().padLeft(2, '0')} min' : '$a min';
}

List<Insight> buildInsights(ScenarioEvaluation e, {required String Function(double ms) time}) {
  final out = <Insight>[];
  if (!e.ready) {
    if (e.errors.isNotEmpty) out.add(Insight(InsightKind.constraint, 'Scenario is contradictory', e.errors.join(' ')));
    if (e.missing.isNotEmpty) {
      out.add(Insight(InsightKind.constraint, 'Needs your input', 'The twin will not guess: ${e.missing.join(', ')}.'));
    }
    return out;
  }
  final cmp = e.comparison!;
  final rec = cmp.recommended == null ? null : cmp.of(cmp.recommended!);

  // 1. Why this plan.
  if (rec != null) {
    final others = cmp.results.where((r) => r.feasible && r.strategy != rec.strategy).toList();
    final parts = <String>[cmp.notes.first.replaceFirst('Recommendation objective: ', 'Objective: ')];
    for (final o in others) {
      final d = (o.completionMs! - rec.completionMs!) / 60000;
      parts.add('${planName(o.strategy)} finishes ${time(o.completionMs!)} — ${d >= 0 ? '${_mins(d)} later' : '${_mins(d)} earlier'}.');
    }
    final costs = cmp.results.where((r) => r.feasible && r.estimatedCost != null).map((r) => r.estimatedCost).toSet();
    if (costs.length == 1 && cmp.results.where((r) => r.feasible).length > 1) {
      parts.add('Estimated cost is identical across plans: the price does not depend on the hour.');
    }
    out.add(Insight(InsightKind.preferable, '${planName(rec.strategy)} — done ${time(rec.completionMs!)}', parts.join(' ')));
  }

  // 2. Constraints.
  for (final r in cmp.results.where((r) => !r.feasible)) {
    out.add(Insight(InsightKind.constraint, '${planName(r.strategy)} not possible', reasonText(r)));
  }

  // 3. Biggest uncertainty.
  final basisText = switch (e.powerBasis) {
    'MEASURED_SIMULATED' => 'Charging power comes from a SIMULATED meter.',
    'MEASURED_UNVERIFIED' => 'Charging power is measured but the current channel is not calibrated (±20 % assumed).',
    'MEASURED_REAL' => 'Charging power is measured live (±5 % assumed).',
    'HISTORY' || 'HISTORY_SIMULATED' => 'Charging power is an average of past sessions (±25 % assumed).',
    _ => 'Charging power is your input (±20 % assumed).',
  };
  final top = e.sensitivities.isEmpty ? null : e.sensitivities.first;
  out.add(Insight(
    InsightKind.uncertainty,
    'Biggest uncertainty: ${top?.factor.toLowerCase() ?? 'charging power'}',
    [
      basisText,
      if (e.efficiencyAssumed) 'Charging efficiency is assumed (90 %).',
      if (rec != null && !rec.worstCaseFeasible) 'At the low end of the power band this plan would miss the target.',
      if (rec != null && rec.latestMs != null && rec.earliestMs != null)
        'Completion band: ${time(rec.earliestMs!)} – ${time(rec.latestMs!)}.',
    ].join(' '),
  ));

  // 4. What if.
  if (top != null) {
    final body = top.becomesInfeasible
        ? '${top.factor} ${top.change}: the plan would no longer meet the target.'
        : top.becomesFeasible
            ? '${top.factor} ${top.change}: the plan would become feasible.'
            : top.deltaMinutes == null
                ? '${top.factor} ${top.change}: completion not comparable.'
                : '${top.factor} ${top.change}: completion moves ${_mins(top.deltaMinutes!)} ${top.deltaMinutes! >= 0 ? 'later' : 'earlier'}.';
    out.add(Insight(InsightKind.whatIf, 'What if', body));
  }

  // 5. Which measurement would help most.
  final m = switch (e.powerBasis) {
    'MEASURED_SIMULATED' || 'HISTORY_SIMULATED' => 'Real electrical metering (the current build uses a simulated meter).',
    'MEASURED_UNVERIFIED' => 'Calibrate the current transformer against a reference meter (serial `cal`).',
    'USER' || 'HISTORY' => 'A live charging session, so the twin can use measured power instead of an assumption.',
    _ => e.efficiencyAssumed
        ? 'Your real charging efficiency: compare the kWh the car reports with the kWh the wallbox measured.'
        : 'Battery % read from the car at the start of each session.',
  };
  out.add(Insight(InsightKind.measurement, 'Most useful extra data', m));
  return out;
}
