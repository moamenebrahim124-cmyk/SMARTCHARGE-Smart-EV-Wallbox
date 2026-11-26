import 'package:flutter/foundation.dart';

import '../domain/data_source.dart';
import '../edge_ai/anomaly_status.dart';
import 'charging_session.dart';
import 'charging_status.dart';
import 'electrical_measurements.dart';
import 'fault_code.dart';
import 'wallbox_status.dart';

/// One consistent snapshot pushed by the wallbox (one telemetry frame).
/// Status, state and measurements always belong to the same instant.
@immutable
class WallboxTelemetry {
  const WallboxTelemetry({
    required this.status,
    required this.chargingStatus,
    required this.measurements,
    this.activeSession,
    this.faults = const {},
    this.sequence = 0,
    this.origin = DataSource.real,
    this.anomaly,
  });

  final WallboxStatus status;
  final ChargingStatus chargingStatus;
  final ElectricalMeasurements measurements;
  final ChargingSession? activeSession;
  final Set<FaultCode> faults;

  /// Monotonic frame counter from the ESP32 (detects dropped frames).
  final int sequence;

  /// Where this frame comes from (SIM = virtual wallbox, REAL = ESP32).
  final DataSource origin;

  /// Edge-AI anomaly detector output (firmware Run 3, advisory); null when absent.
  final AnomalyStatus? anomaly;
}
