import 'package:flutter/foundation.dart';

enum AuthenticationMethod {
  rfid('RFID'),
  app('APP'),
  none('NONE');

  const AuthenticationMethod(this.wire);
  final String wire;
  static AuthenticationMethod fromWire(String? s) =>
      values.firstWhere((e) => e.wire == s, orElse: () => AuthenticationMethod.none);
}

enum SessionFinalStatus {
  active('ACTIVE'),
  completed('COMPLETED'),
  stoppedByUser('STOPPED_BY_USER'),
  autoStopped('AUTO_STOPPED'),
  gridLoss('GRID_LOSS'),
  fault('FAULT'),
  communicationLoss('COMM_LOSS');

  const SessionFinalStatus(this.wire);
  final String wire;
  static SessionFinalStatus fromWire(String? s) =>
      values.firstWhere((e) => e.wire == s, orElse: () => SessionFinalStatus.completed);
}

/// Downsampled point of a session's power curve.
@immutable
class PowerSample {
  const PowerSample(this.time, this.watts);
  final DateTime time;
  final double watts;
}

@immutable
class ChargingSession {
  const ChargingSession({
    required this.sessionId,
    required this.startTime,
    required this.energyWh,
    required this.averagePowerW,
    required this.peakPowerW,
    required this.authenticationMethod,
    required this.finalStatus,
    this.endTime,
    this.userLabel,
    this.averageVoltage,
    this.averageCurrent,
    this.averagePowerFactor,
    this.averageFrequency,
    this.powerProfile = const [],
    this.energyMeasured = true,
  });

  final String sessionId;

  /// False when the wallbox could not measure energy (no voltage sensor fitted:
  /// it reports energyWh = null). [energyWh] is then 0 as a placeholder and must
  /// be shown as "not measured" and never counted in cost / totals.
  final bool energyMeasured;
  final DateTime startTime;
  final DateTime? endTime;
  final double energyWh;
  final double averagePowerW;
  final double peakPowerW;
  final AuthenticationMethod authenticationMethod;

  /// Friendly card holder label resolved by the ESP32 (never the raw UID).
  final String? userLabel;
  final SessionFinalStatus finalStatus;
  final double? averageVoltage;
  final double? averageCurrent;
  final double? averagePowerFactor;
  final double? averageFrequency;
  final List<PowerSample> powerProfile;

  bool get isActive => finalStatus == SessionFinalStatus.active;

  Duration duration([DateTime? now]) => (endTime ?? now ?? DateTime.now()).difference(startTime);

  ChargingSession copyWith({
    DateTime? endTime,
    double? energyWh,
    double? averagePowerW,
    double? peakPowerW,
    SessionFinalStatus? finalStatus,
    double? averageVoltage,
    double? averageCurrent,
    double? averagePowerFactor,
    double? averageFrequency,
    List<PowerSample>? powerProfile,
  }) {
    return ChargingSession(
      sessionId: sessionId,
      startTime: startTime,
      endTime: endTime ?? this.endTime,
      energyWh: energyWh ?? this.energyWh,
      averagePowerW: averagePowerW ?? this.averagePowerW,
      peakPowerW: peakPowerW ?? this.peakPowerW,
      authenticationMethod: authenticationMethod,
      userLabel: userLabel,
      finalStatus: finalStatus ?? this.finalStatus,
      averageVoltage: averageVoltage ?? this.averageVoltage,
      averageCurrent: averageCurrent ?? this.averageCurrent,
      averagePowerFactor: averagePowerFactor ?? this.averagePowerFactor,
      averageFrequency: averageFrequency ?? this.averageFrequency,
      powerProfile: powerProfile ?? this.powerProfile,
      energyMeasured: energyMeasured,
    );
  }
}
