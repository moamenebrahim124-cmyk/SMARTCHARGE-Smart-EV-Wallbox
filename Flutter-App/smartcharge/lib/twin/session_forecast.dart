// Digital Twin — session forecast (prediction engine).
//
// Inputs → expected trajectory of one charging session: power, energy,
// duration, completion time and cost. Nominal conditions only: no sensor
// noise, no house-load pauses, no voltage events — those are what the
// Simulator produces and what the comparison layer explains.
//
// Uses the shared domain math (domain/charging_math.dart). Never reads the
// Simulator (enforced by test/sim_isolation_test.dart).

import '../domain/charging_math.dart';
import '../models/tariff.dart';

class SessionForecastInput {
  const SessionForecastInput({
    required this.startTime,
    required this.chargerSettingA,
    required this.voltageV,
    required this.assumptions,
    required this.monthToDateKwh,
    required this.tariff,
    this.targetAcWh,
  });

  final DateTime startTime;

  /// Manual setting on the portable charger.
  final double chargerSettingA;
  final double voltageV;
  final ChargingAssumptions assumptions;

  /// Household kWh this month before the session.
  final double monthToDateKwh;
  final ElectricityTariff tariff;

  /// AC energy the vehicle will take; null = unknown (no duration/completion).
  final double? targetAcWh;
}

class ForecastPoint {
  const ForecastPoint(this.offset, this.energyWh, this.costEgp);
  final Duration offset;
  final double energyWh;
  final double costEgp;
}

class SessionForecast {
  const SessionForecast({
    required this.input,
    required this.powerW,
    required this.duration,
    required this.completion,
    required this.energyWh,
    required this.costEgp,
    required this.batteryWh,
    required this.trajectory,
    required this.assumptions,
  });

  final SessionForecastInput input;

  /// Expected active power while charging [W].
  final double powerW;

  /// Time to deliver the target (null when no target).
  final Duration? duration;
  final DateTime? completion;

  /// Expected AC energy of the full session (null when no target).
  final double? energyWh;
  final double? costEgp;
  final double? batteryWh;
  final List<ForecastPoint> trajectory;
  final List<String> assumptions;

  /// Expected AC energy after [elapsed] of uninterrupted charging.
  double energyAt(Duration elapsed) {
    final e = ChargingMath.energyWh(powerW, elapsed);
    final t = input.targetAcWh;
    return t == null || e < t ? e : t;
  }

  double costFor(double energyWh) =>
      ChargingMath.sessionCostEgp(input.tariff, monthToDateKwh: input.monthToDateKwh, sessionWh: energyWh);
}

/// Deterministic forecast for one session.
SessionForecast forecastSession(SessionForecastInput i, {int points = 24}) {
  final p = ChargingMath.activePowerW(i.voltageV, i.chargerSettingA, i.assumptions.powerFactor);
  final target = i.targetAcWh;
  final dur = target == null ? null : ChargingMath.durationFor(target, p);
  final cost = target == null
      ? null
      : ChargingMath.sessionCostEgp(i.tariff, monthToDateKwh: i.monthToDateKwh, sessionWh: target);
  final traj = <ForecastPoint>[];
  if (dur != null) {
    for (var k = 0; k <= points; k++) {
      final off = dur * (k / points);
      final e = ChargingMath.energyWh(p, off).clamp(0, target!).toDouble();
      traj.add(ForecastPoint(off, e, ChargingMath.sessionCostEgp(i.tariff, monthToDateKwh: i.monthToDateKwh, sessionWh: e)));
    }
  }
  return SessionForecast(
    input: i,
    powerW: p,
    duration: dur,
    completion: dur == null ? null : i.startTime.add(dur),
    energyWh: target,
    costEgp: cost,
    batteryWh: target == null ? null : ChargingMath.batteryWh(target, i.assumptions.chargerEfficiency),
    trajectory: traj,
    assumptions: [
      'Constant ${i.chargerSettingA.toStringAsFixed(0)} A (portable charger setting) at ${i.voltageV.toStringAsFixed(0)} V nominal.',
      ...i.assumptions.describe().where((a) => !a.contains('taper')),
      'No house-load pauses, voltage events or sensor errors (nominal prediction).',
      'Cost = monthly bill with the session − bill without it (from ${i.monthToDateKwh.toStringAsFixed(0)} kWh this month, '
          '${i.tariff.rule.label}). Start time does not change it.',
    ],
  );
}
