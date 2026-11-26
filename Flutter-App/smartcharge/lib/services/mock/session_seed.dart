import 'dart:math' as math;

import '../../models/models.dart';

/// Generates plausible historical sessions whose statistics are *derived*
/// from a physically consistent power curve (not invented independently).
abstract final class SessionSeed {
  static const _statuses = [
    SessionFinalStatus.completed,
    SessionFinalStatus.completed,
    SessionFinalStatus.stoppedByUser,
    SessionFinalStatus.completed,
    SessionFinalStatus.gridLoss,
    SessionFinalStatus.completed,
    SessionFinalStatus.autoStopped,
    SessionFinalStatus.completed,
  ];

  static List<ChargingSession> history(DateTime now, {int count = 14, int seed = 7}) {
    final rng = math.Random(seed);
    final out = <ChargingSession>[];
    var day = DateTime(now.year, now.month, now.day);
    for (var i = 0; i < count; i++) {
      // Roughly one session per day, sometimes two, sometimes a skipped day.
      final skip = rng.nextDouble() < 0.25 ? 1 : 0;
      if (i > 0 && rng.nextDouble() > 0.2) day = day.subtract(Duration(days: 1 + skip));
      final hour = 17 + rng.nextInt(5);
      var start = day.add(Duration(hours: hour, minutes: rng.nextInt(60)));
      if (start.isAfter(now.subtract(const Duration(hours: 3)))) start = start.subtract(const Duration(days: 1));
      final minutes = 45 + rng.nextInt(120);
      final amps = rng.nextDouble() < 0.3 ? 10.0 : 16.0;
      final status = _statuses[i % _statuses.length];
      out.add(build(
        id: 'S-${(2400 - i).toString().padLeft(5, '0')}',
        start: start,
        duration: Duration(minutes: minutes),
        amps: amps,
        status: status,
        rng: rng,
      ));
    }
    out.sort((a, b) => b.startTime.compareTo(a.startTime));
    return out;
  }

  /// Integrates a CC → taper current profile into a session.
  static ChargingSession build({
    required String id,
    required DateTime start,
    required Duration duration,
    required double amps,
    required SessionFinalStatus status,
    required math.Random rng,
    Duration step = const Duration(minutes: 1),
  }) {
    final samples = <PowerSample>[];
    final total = duration.inSeconds;
    final dt = step.inSeconds;
    final taper = status == SessionFinalStatus.completed || status == SessionFinalStatus.autoStopped;
    var energy = 0.0, peak = 0.0, sumV = 0.0, sumI = 0.0, sumPf = 0.0;
    var n = 0, nPf = 0;
    final vs = 229.0 + rng.nextDouble() * 3;
    for (var t = 0; t <= total; t += dt) {
      final x = t / total;
      var i = amps * (1 - math.exp(-t / 20.0));
      if (taper && x > 0.85) i *= math.max(0.15, 1 - (x - 0.85) / 0.17);
      i += (rng.nextDouble() - 0.5) * 0.15;
      i = math.max(0, i);
      final v = vs - i * 0.09 + (rng.nextDouble() - 0.5) * 0.6;
      final pf = i < 0.1 ? 0.0 : (0.995 - 0.22 * math.exp(-i / 2.2)).clamp(0.5, 0.999);
      final p = v * i * pf;
      energy += p * dt / 3600;
      if (p > peak) peak = p;
      sumV += v; sumI += i; n++;
      if (pf > 0) { sumPf += pf; nPf++; }
      samples.add(PowerSample(start.add(Duration(seconds: t)), p));
    }
    final hours = total / 3600;
    return ChargingSession(
      sessionId: id,
      startTime: start,
      endTime: start.add(duration),
      energyWh: energy,
      averagePowerW: energy / hours,
      peakPowerW: peak,
      authenticationMethod: AuthenticationMethod.rfid,
      userLabel: 'Owner',
      finalStatus: status,
      averageVoltage: sumV / n,
      averageCurrent: sumI / n,
      averagePowerFactor: nPf == 0 ? null : sumPf / nPf,
      averageFrequency: 50.0 + (rng.nextDouble() - 0.5) * 0.02,
      powerProfile: samples,
    );
  }
}
