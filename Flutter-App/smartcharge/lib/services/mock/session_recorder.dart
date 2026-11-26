import '../../models/models.dart';

/// Accumulates statistics for one session the way the ESP32 firmware would.
class SessionRecorder {
  SessionRecorder({
    required this.sessionId,
    required this.startTime,
    required this.authenticationMethod,
    this.userLabel,
    this.sampleEvery = const Duration(seconds: 5),
  });

  final String sessionId;
  final DateTime startTime;
  final AuthenticationMethod authenticationMethod;
  final String? userLabel;
  final Duration sampleEvery;

  double energyWh = 0;
  double peakW = 0;
  double _sumV = 0, _sumI = 0, _sumPf = 0, _sumF = 0;
  int _nV = 0, _nI = 0, _nPf = 0, _nF = 0;
  final List<PowerSample> profile = [];
  DateTime? _lastSample;

  static const _maxSamples = 1500;

  /// Seed from pre-existing history (e.g. a session already in progress).
  void seed({required double energyWh, required List<PowerSample> samples, required double avgV, required double avgI, required double avgPf}) {
    this.energyWh = energyWh;
    profile.addAll(samples);
    for (final s in samples) {
      if (s.watts > peakW) peakW = s.watts;
    }
    final n = samples.length;
    _sumV = avgV * n; _nV = n;
    _sumI = avgI * n; _nI = n;
    _sumPf = avgPf * n; _nPf = n;
    _sumF = 50.0 * n; _nF = n;
    _lastSample = samples.isEmpty ? null : samples.last.time;
  }

  void add(ElectricalMeasurements m, {required bool energized}) {
    if (m.energy != null) energyWh = m.energy!;
    if (!energized) return;
    final p = m.power;
    if (p != null && p > peakW) peakW = p;
    if (m.voltage != null) { _sumV += m.voltage!; _nV++; }
    if (m.current != null) { _sumI += m.current!; _nI++; }
    if (m.powerFactor != null) { _sumPf += m.powerFactor!; _nPf++; }
    if (m.frequency != null) { _sumF += m.frequency!; _nF++; }
    if (p != null && (_lastSample == null || m.timestamp.difference(_lastSample!) >= sampleEvery)) {
      profile.add(PowerSample(m.timestamp, p));
      _lastSample = m.timestamp;
      if (profile.length > _maxSamples) {
        // Decimate: keep every other point to bound memory.
        final kept = [for (var i = 0; i < profile.length; i += 2) profile[i]];
        profile
          ..clear()
          ..addAll(kept);
      }
    }
  }

  ChargingSession snapshot({required DateTime now, SessionFinalStatus status = SessionFinalStatus.active, DateTime? endTime}) {
    final end = endTime ?? now;
    final hours = end.difference(startTime).inMilliseconds / 3.6e6;
    return ChargingSession(
      sessionId: sessionId,
      startTime: startTime,
      endTime: status == SessionFinalStatus.active ? null : end,
      energyWh: energyWh,
      averagePowerW: hours > 0 ? energyWh / hours : 0,
      peakPowerW: peakW,
      authenticationMethod: authenticationMethod,
      userLabel: userLabel,
      finalStatus: status,
      averageVoltage: _nV == 0 ? null : _sumV / _nV,
      averageCurrent: _nI == 0 ? null : _sumI / _nI,
      averagePowerFactor: _nPf == 0 ? null : _sumPf / _nPf,
      averageFrequency: _nF == 0 ? null : _sumF / _nF,
      powerProfile: List.unmodifiable(profile),
    );
  }
}
