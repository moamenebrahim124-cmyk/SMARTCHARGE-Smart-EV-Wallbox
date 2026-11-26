import 'package:flutter/foundation.dart';

/// What happened in the virtual wallbox. The comparison layer reads these to
/// explain why the simulation deviates from the Digital Twin's prediction.
enum SimEventKind {
  sessionStarted,
  pausedByLoadManager,
  pausedByUser,
  pausedByUndervoltage,
  resumed,
  sessionEnded,
  targetReached,
  voltageChanged,
  houseSpike,
  chargerSettingChanged,
  noiseChanged,
  linkLost,
  linkRestored,
  telemetryStale,
  telemetryResumed,
  faultRaised,
  faultCleared,
  commandRejected,
  rfid,
  speedChanged,
  info,
}

/// Why the simulated contactor was open during a session.
enum PauseCause { loadManager, user, undervoltage }

@immutable
class SimEvent {
  const SimEvent({required this.at, required this.simTime, required this.kind, required this.message, this.value});

  /// Monotonic sim time since the start of the run.
  final Duration at;

  /// Simulated wall-clock time.
  final DateTime simTime;
  final SimEventKind kind;
  final String message;

  /// Optional number (volts, amps, …) for the explanation engine.
  final double? value;
}
