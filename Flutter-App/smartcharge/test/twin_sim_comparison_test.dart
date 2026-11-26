import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/comparison/twin_sim_comparison.dart';
import 'package:smartcharge/domain/charging_math.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/sim_event.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/twin/session_forecast.dart';
import 'package:smartcharge/twin/twin_engine.dart';

SimSessionSummary run(SimPreset p, {Duration for_ = const Duration(hours: 5)}) {
  final w = VirtualWallbox(config: p.config)..quickStart();
  w.advanceSim(for_);
  return w.summary()!;
}

void main() {
  test('forecast: P = V·I·PF, duration = E/P, cost = tier difference, independent of start time', () {
    SessionForecast at(int hour) => forecastSession(SessionForecastInput(
          startTime: DateTime(2026, 10, 26, hour),
          chargerSettingA: 16,
          voltageV: 230,
          assumptions: const ChargingAssumptions(),
          monthToDateKwh: 190,
          tariff: ElectricityTariff.egyptResidential2026,
          targetAcWh: 10000,
        ));
    final a = at(2), b = at(19);
    expect(a.powerW, closeTo(3606.4, 1e-9));
    expect(a.duration!.inSeconds, (10000 / 3606.4 * 3600).round());
    expect(a.costEgp, b.costEgp, reason: 'no time-of-use: start time does not change cost');
    expect(a.costEgp, closeTo(ElectricityTariff.egyptResidential2026.sessionCost(monthToDateKwh: 190, sessionKwh: 10), 1e-9));
    expect(a.trajectory.last.energyWh, closeTo(10000, 1e-6));
    expect(b.completion, DateTime(2026, 10, 26, 19).add(b.duration!));
  });

  test('forecast agrees with the existing Twin engine (simulatePlan NOW) on charging time', () {
    final f = forecastSession(SessionForecastInput(
      startTime: DateTime.utc(2026, 10, 26, 18),
      chargerSettingA: 16,
      voltageV: 230,
      assumptions: const ChargingAssumptions(),
      monthToDateKwh: 0,
      tariff: ElectricityTariff.egyptResidential2026,
      targetAcWh: 12000,
    ));
    final r = simulatePlan(TwinInput(
      startMs: DateTime.utc(2026, 10, 26, 18).millisecondsSinceEpoch,
      tzOffsetMin: 0,
      powerW: f.powerW,
      powerBasis: 'MANUAL',
      targetWh: 12000,
      strategy: TwinStrategy.now,
    ));
    expect(r.chargingMinutes, closeTo(f.duration!.inSeconds / 60, 0.1));
  });

  test('normal 16 A session: simulation matches the twin within ~2 %', () {
    final c = compareTwinAndSim(run(SimPreset.normal16));
    expect(c.basis, ComparisonBasis.target);
    expect(c.metric('Energy').deltaPct!.abs(), lessThan(0.1));
    expect(c.metric('Power').deltaPct!.abs(), lessThan(2));
    expect(c.metric('Duration').deltaPct!.abs(), lessThan(2));
    expect(c.metric('Cost').deltaPct!.abs(), lessThan(0.1));
    expect(c.completionSimulated, isNotNull);
    // The small supply-impedance sag is explained, nothing else.
    expect(c.explanations.any((e) => e.text.contains('voltage sag')), isTrue);
    expect(c.explanations.any((e) => e.text.contains('paused')), isFalse);
  });

  test('house peak: the extra duration is explained by load-management pauses', () {
    final s = run(SimPreset.housePeak);
    final c = compareTwinAndSim(s);
    final paused = s.paused[PauseCause.loadManager]!;
    expect(paused.inMinutes, greaterThanOrEqualTo(25));
    final dDur = c.metric('Duration').delta!; // minutes
    // The explained parts add up: pauses + slower charging (supply sag) = Δ duration.
    final slower = (s.energized - c.forecast.duration!).inSeconds / 60;
    expect(dDur, closeTo(paused.inSeconds / 60 + slower, 0.1));
    expect(c.explanations.any((e) => e.metric == 'Duration' && e.text.contains('lower delivered power')), isTrue);
    final e = c.explanations.firstWhere((e) => e.text.contains('paused by house load limit'));
    expect(e.text, startsWith('+${(paused.inSeconds / 60).toStringAsFixed(0)} min: paused by house load limit (1×'));
    expect(e.at!.inMinutes, 20);
  });

  test('low evening voltage (~200 V, Run 6): sag lowers power, the session is NOT ended early', () {
    final c = compareTwinAndSim(run(SimPreset.lowEveningVoltage));
    expect(c.metric('Power').deltaPct!, lessThan(-2));
    expect(c.explanations.any((e) => e.metric == 'Power' && e.text.contains('voltage sag')), isTrue);
    expect(c.explanations.any((e) => e.text.contains('ended early') && e.text.contains('FAULT')), isFalse);
  });

  test('undervoltage dip: the pause is explained (Run 6 policy)', () {
    final c = compareTwinAndSim(run(SimPreset.egyptUndervoltageDip));
    expect(c.explanations.any((e) => e.metric == 'Duration' && e.text.contains('paused by undervoltage')), isTrue);
  });

  test('telemetry loss does not change energy; the data gap is explained', () {
    final normal = run(SimPreset.normal16), lost = run(SimPreset.telemetryLoss);
    expect(lost.energyWh, closeTo(normal.energyWh, 1e-6));
    final c = compareTwinAndSim(lost);
    expect(c.explanations.any((e) => e.metric == 'Data' && e.text.startsWith('5.0 min without connection')), isTrue);
    final stale = compareTwinAndSim(run(SimPreset.staleData));
    expect(stale.explanations.any((e) => e.text.contains('STALE')), isTrue);
  });

  test('noisy sensors: noise and drift are named as the cause of the current deviation', () {
    final c = compareTwinAndSim(run(SimPreset.noisySensors));
    expect(c.explanations.any((e) => e.text.contains('sensor noise')), isTrue);
    expect(c.explanations.any((e) => e.text.contains('drift')), isTrue);
  });

  test('running session during a load-management pause: the energy gap is explained by the pause', () {
    final s = run(SimPreset.housePeak, for_: const Duration(minutes: 35));
    expect(s.isActive, isTrue);
    final c = compareTwinAndSim(s);
    final paused = s.paused[PauseCause.loadManager]!;
    final e = c.explanations.firstWhere((e) => e.metric == 'Energy');
    expect(e.text, contains('min paused'));
    final lostKwh = ChargingMath.energyWh(c.forecast.powerW, paused) / 1000;
    expect(c.metric('Energy').delta!, closeTo(-lostKwh, 0.05));
  });

  test('a running session is compared at the same elapsed time', () {
    final c = compareTwinAndSim(run(SimPreset.normal16, for_: const Duration(minutes: 30)));
    expect(c.basis, ComparisonBasis.elapsed);
    expect(c.summary.isActive, isTrue);
    expect(c.metric('Energy').expected, closeTo(c.forecast.energyAt(const Duration(minutes: 30)) / 1000, 1e-9));
    expect(c.metric('Energy').deltaPct!.abs(), lessThan(2));
  });
}
