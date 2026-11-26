// Comparison layer: Digital Twin prediction vs. Simulator outcome.
//
// The ONLY place that reads both sides. The Simulator never calls the Twin to
// generate readings, the Twin never reads Simulator internals: this layer
// builds the Twin's input from the scenario's declared inputs (carried in the
// session summary), runs the forecast and explains each deviation with the
// Simulator's event log. Pure Dart; no widget computes any of this.

import 'dart:math' as math;

import '../domain/charging_math.dart';
import '../models/charging_session.dart';
import '../simulator/sim_event.dart';
import '../simulator/virtual_wallbox.dart';
import '../twin/session_forecast.dart';

enum ComparisonBasis {
  /// The simulated vehicle reached its target: compare full sessions.
  target,

  /// Session still running or ended early: compare at the same elapsed time.
  elapsed,
}

class MetricComparison {
  const MetricComparison(this.metric, this.unit, this.expected, this.simulated, {this.decimals = 1});
  final String metric;
  final String unit;
  final double? expected;
  final double? simulated;
  final int decimals;

  double? get delta => expected == null || simulated == null ? null : simulated! - expected!;
  double? get deltaPct => delta == null || expected == null || expected == 0 ? null : delta! / expected! * 100;
}

class DeviationExplanation {
  const DeviationExplanation(this.metric, this.text, {this.at});

  /// Which metric this explains (Power, Energy, Duration, Cost, Data).
  final String metric;

  /// e.g. "+12 min: paused by house load limit".
  final String text;

  /// Session offset of the first related event, if any.
  final Duration? at;
}

class TwinSimComparison {
  const TwinSimComparison({
    required this.summary,
    required this.forecast,
    required this.basis,
    required this.metrics,
    required this.explanations,
    required this.completionExpected,
    required this.completionSimulated,
  });

  final SimSessionSummary summary;
  final SessionForecast forecast;
  final ComparisonBasis basis;
  final List<MetricComparison> metrics;
  final List<DeviationExplanation> explanations;
  final DateTime? completionExpected;
  final DateTime? completionSimulated;

  MetricComparison metric(String name) => metrics.firstWhere((m) => m.metric == name);
}

/// The Twin's input for a simulated session (declared scenario inputs only).
SessionForecastInput forecastInputFor(SimSessionSummary s) => SessionForecastInput(
      startTime: s.startTime,
      chargerSettingA: s.chargerSettingA,
      voltageV: s.nominalVoltageV,
      assumptions: s.assumptions,
      monthToDateKwh: s.monthToDateKwhAtStart,
      tariff: s.tariff,
      targetAcWh: s.targetAcWh,
    );

String _mins(Duration d) {
  final m = d.inSeconds / 60;
  return m >= 10 ? m.toStringAsFixed(0) : m.toStringAsFixed(1);
}

String _signedMin(Duration d) => '${d.isNegative ? '−' : '+'}${_mins(d.abs())} min';
String _pct(double v) => '${v < 0 ? '−' : '+'}${v.abs().toStringAsFixed(1)} %';

TwinSimComparison compareTwinAndSim(SimSessionSummary s) {
  final f = forecastSession(forecastInputFor(s));
  final reached = s.targetReachedAfter != null;
  final basis = reached ? ComparisonBasis.target : ComparisonBasis.elapsed;

  final expEnergy = reached ? f.energyWh! : f.energyAt(s.elapsed);
  final expCost = f.costFor(expEnergy);
  final simDuration = s.targetReachedAfter ?? s.elapsed;
  final expDuration = reached ? f.duration : (f.duration == null ? s.elapsed : (s.elapsed < f.duration! ? s.elapsed : f.duration));

  final metrics = [
    MetricComparison('Power', 'W', f.powerW, s.averagePowerW, decimals: 0),
    MetricComparison('Energy', 'kWh', expEnergy / 1000, s.energyWh / 1000, decimals: 2),
    MetricComparison('Duration', 'min', expDuration == null ? null : expDuration.inSeconds / 60, simDuration.inSeconds / 60),
    MetricComparison('Cost', 'EGP', expCost, s.costEgp, decimals: 2),
  ];

  final ex = <DeviationExplanation>[];
  Duration? firstAt(SimEventKind k) {
    for (final e in s.events) {
      if (e.kind == k) return e.at - s.events.first.at;
    }
    return null;
  }

  // Pauses → duration.
  final lmPause = s.paused[PauseCause.loadManager] ?? Duration.zero;
  if (lmPause > Duration.zero) {
    final n = s.pauseCount[PauseCause.loadManager] ?? 1;
    final at = firstAt(SimEventKind.pausedByLoadManager);
    ex.add(DeviationExplanation('Duration',
        '${_signedMin(lmPause)}: paused by house load limit ($n×${at == null ? '' : ', first at ${_signedMin(at)}'})',
        at: at));
  }
  final userPause = s.paused[PauseCause.user] ?? Duration.zero;
  if (userPause > Duration.zero) {
    ex.add(DeviationExplanation('Duration', '${_signedMin(userPause)}: paused by virtual command',
        at: firstAt(SimEventKind.pausedByUser)));
  }
  final uvPause = s.paused[PauseCause.undervoltage] ?? Duration.zero;
  if (uvPause > Duration.zero) {
    final at = firstAt(SimEventKind.pausedByUndervoltage);
    ex.add(DeviationExplanation('Duration',
        '${_signedMin(uvPause)}: paused by undervoltage (< 195 V for 10 s; resumes at ≥ 200 V for 30 s)'
        '${at == null ? '' : ', first at ${_signedMin(at)}'}',
        at: at));
  }

  // Power decomposition: P = V·I·PF; PF is the same assumption on both sides.
  final avgV = s.averageVoltage, avgI = s.averageCurrent;
  if (avgV != null && avgI != null) {
    final vPct = (avgV / s.nominalVoltageV - 1) * 100;
    final iPct = (avgI / s.chargerSettingA - 1) * 100;
    if (vPct.abs() >= 0.5) {
      final sag = vPct < 0;
      ex.add(DeviationExplanation(
        'Power',
        '${_pct(vPct)} power: ${sag ? 'voltage sag' : 'higher voltage'} (avg ${avgV.toStringAsFixed(0)} V'
            '${s.minVoltage != null && sag ? ', min ${s.minVoltage!.toStringAsFixed(0)} V' : ''} vs ${s.nominalVoltageV.toStringAsFixed(0)} V nominal)',
        at: firstAt(SimEventKind.voltageChanged),
      ));
    }
    if (iPct.abs() >= 0.5) {
      final settingAt = firstAt(SimEventKind.chargerSettingChanged);
      final cause = settingAt != null
          ? 'charger setting changed during the session (first at ${_signedMin(settingAt)})'
          : s.driftPctPerHour != 0
              ? 'current-sensor drift ${s.driftPctPerHour.toStringAsFixed(1)} %/h (reading, not real power)'
              : s.assumptions.taperEnabled
                  ? 'end-of-charge taper (APPROXIMATE model)'
                  : s.noisePct > 0
                      ? 'sensor noise'
                      : 'soft-start ramp and supply-impedance effects';
      ex.add(DeviationExplanation('Power', '${_pct(iPct)} current vs the ${s.chargerSettingA.toStringAsFixed(0)} A setting: $cause',
          at: settingAt));
    }
    // Lower/higher power stretches or shortens the time actually charging.
    if (reached && f.duration != null) {
      final extra = s.energized - f.duration!;
      if (extra.inSeconds.abs() >= 30) {
        // Measured power is only quoted when the meter is error-free.
        final exact = s.noisePct == 0 && s.driftPctPerHour == 0;
        ex.add(DeviationExplanation('Duration',
            '${_signedMin(extra)}: ${extra.isNegative ? 'higher' : 'lower'} delivered power while charging'
                '${exact ? ' (${s.averagePowerW!.toStringAsFixed(0)} W vs ${f.powerW.toStringAsFixed(0)} W expected)' : ''}'));
      }
    }
  }

  // Target reached but the meter reads a different energy → measurement error.
  if (reached) {
    final ePct = (s.energyWh / expEnergy - 1) * 100;
    if (ePct.abs() >= 0.3) {
      ex.add(DeviationExplanation('Energy',
          '${_pct(ePct)} measured energy: ${s.driftPctPerHour != 0 ? 'current-sensor drift ${s.driftPctPerHour.toStringAsFixed(1)} %/h' : 'sensor noise'} '
              '(meter reading; the vehicle received the target energy)'));
    }
  }

  // Compared at the same elapsed time: energy not delivered while paused.
  final pausedTotal = lmPause + userPause + uvPause;
  if (!reached && pausedTotal > Duration.zero) {
    final lost = ChargingMath.energyWh(f.powerW, pausedTotal);
    ex.add(DeviationExplanation('Energy',
        '−${(lost / 1000).toStringAsFixed(2)} kWh so far: ${_mins(pausedTotal)} min paused (contactor open, no energy)',
        at: firstAt(SimEventKind.pausedByLoadManager) ??
            firstAt(SimEventKind.pausedByUndervoltage) ??
            firstAt(SimEventKind.pausedByUser)));
  }

  // Session ended early → energy.
  final st = s.finalStatus;
  if (!reached && st != null && st != SessionFinalStatus.completed) {
    final endEvent = s.events.lastWhere((e) => e.kind == SimEventKind.sessionEnded, orElse: () => s.events.last);
    final fault = s.events.where((e) => e.kind == SimEventKind.faultRaised).toList();
    final why = switch (st) {
      SessionFinalStatus.fault => 'FAULT${fault.isEmpty ? '' : ' — ${fault.last.message}'}',
      SessionFinalStatus.stoppedByUser => 'stopped by virtual command',
      SessionFinalStatus.gridLoss => 'grid lost',
      _ => st.name,
    };
    final missing = (f.energyWh ?? expEnergy) - s.energyWh;
    ex.add(DeviationExplanation('Energy',
        '−${(missing / 1000).toStringAsFixed(2)} kWh vs the full session: ended early at '
            '${_signedMin(endEvent.at - s.events.first.at)} ($why)',
        at: endEvent.at - s.events.first.at));
  }

  // Data-quality effects (do not change the energy itself).
  if (s.noisePct > 0) {
    ex.add(DeviationExplanation('Data',
        '±${s.noisePct.toStringAsFixed(1)} % sensor noise per reading (random — mostly averages out over the session)'));
  }
  if (s.linkLost > Duration.zero) {
    ex.add(DeviationExplanation('Data',
        '${_mins(s.linkLost)} min without connection: no telemetry, energy unaffected '
            '(the wallbox keeps charging on link loss — current firmware policy)',
        at: firstAt(SimEventKind.linkLost)));
  }
  if (s.stale > Duration.zero) {
    ex.add(DeviationExplanation('Data', '${_mins(s.stale)} min of STALE telemetry: displayed values frozen, energy unaffected',
        at: firstAt(SimEventKind.telemetryStale)));
  }

  // Cost.
  final dCost = s.costEgp - expCost;
  if (dCost.abs() >= 0.01) {
    final crossed = ChargingMath.tiersCrossed(s.tariff, s.monthToDateKwhAtStart, s.monthToDateKwhAtStart + s.energyWh / 1000);
    ex.add(DeviationExplanation('Cost',
        '${dCost < 0 ? '−' : '+'}${dCost.abs().toStringAsFixed(2)} EGP: follows the energy difference'
            '${crossed.isEmpty ? '' : ' (tier limit ${crossed.map((c) => c.toStringAsFixed(0)).join(', ')} kWh crossed — ${s.tariff.rule.label})'}'));
  } else {
    final crossed = ChargingMath.tiersCrossed(s.tariff, s.monthToDateKwhAtStart, s.monthToDateKwhAtStart + s.energyWh / 1000);
    if (crossed.isNotEmpty) {
      ex.add(DeviationExplanation('Cost',
          'Both include crossing the ${crossed.map((c) => c.toStringAsFixed(0)).join(', ')} kWh tier limit (${s.tariff.rule.label})'));
    }
  }

  if (ex.isEmpty) {
    ex.add(const DeviationExplanation('All', 'Simulation matches the prediction within tolerance.'));
  }
  ex.sort((a, b) => (a.at ?? const Duration(days: 999)).compareTo(b.at ?? const Duration(days: 999)));

  return TwinSimComparison(
    summary: s,
    forecast: f,
    basis: basis,
    metrics: metrics,
    explanations: ex,
    completionExpected: f.completion,
    completionSimulated: s.completionTime,
  );
}

/// Largest absolute relative deviation among the metrics (for a headline).
double maxDeviationPct(TwinSimComparison c) =>
    c.metrics.map((m) => (m.deltaPct ?? 0).abs()).fold(0.0, math.max);
