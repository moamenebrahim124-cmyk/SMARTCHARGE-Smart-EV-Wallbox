import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'app_settings.dart';
import 'wallbox_controller.dart';

/// How far a displayed electrical value can be trusted.
enum DataProvenance {
  /// Fresh telemetry from a real, reference-calibrated (or not-reported) meter.
  live('LIVE'),

  /// Values come from a simulator (app simulator or a SIMULATED meter build).
  simulated('SIMULATED'),

  /// Real meter, but the current channel is not calibrated against a reference.
  // Displayed as UNCALIBRATED (project-wide label); the backend wire value stays UNVERIFIED.
  unverified('UNCALIBRATED'),

  /// Link up but telemetry stopped arriving — last values, frozen.
  stale('STALE'),

  /// No link to the wallbox.
  offline('OFFLINE'),

  /// Connected, but the source of the values is not known yet.
  unknown('UNKNOWN');

  const DataProvenance(this.label);
  final String label;
}

DataProvenance provenanceOf(WallboxController c, ConnectionMode mode) {
  switch (c.link.phase) {
    case LinkPhase.stale:
      return DataProvenance.stale;
    case LinkPhase.disconnected || LinkPhase.unreachable:
      return DataProvenance.offline;
    case LinkPhase.connecting:
      return DataProvenance.unknown;
    case LinkPhase.connected:
      if (!c.hasTelemetry) return DataProvenance.unknown;
  }
  final s = c.status;
  if (mode == ConnectionMode.simulator || s.measurementSource == 'SIMULATED') return DataProvenance.simulated;
  if (s.currentCalibrated == false) return DataProvenance.unverified;
  if (s.measurementSource == null) return DataProvenance.unknown;
  return DataProvenance.live;
}

/// Where an energy target for "time remaining" comes from.
enum TargetSource { mission, autoStop }

/// Estimates derived from measured session energy plus user-entered vehicle
/// data. Every field is null when an input is missing — nothing is invented.
@immutable
class ChargingEstimates {
  const ChargingEstimates({
    this.socPct,
    this.socAssumesDefaultEfficiency = false,
    this.rangeAddedKm,
    this.remaining,
    this.targetSource,
    this.targetWh,
    this.progress,
  });

  /// Estimated battery %: start % (typed by the user) + energy × efficiency / capacity.
  final double? socPct;
  final bool socAssumesDefaultEfficiency;

  /// Estimated range added this session.
  final double? rangeAddedKm;

  /// Estimated time to the energy target at the current power.
  final Duration? remaining;
  final TargetSource? targetSource;
  final double? targetWh;

  /// 0…1 progress toward the energy target.
  final double? progress;
}

const defaultChargingEfficiencyPct = 90.0;

ChargingEstimates estimateCharging({
  required double? sessionWh,
  required double? powerW,
  double? startSocPct,
  double? capacityKwh,
  double? efficiencyPct,
  double? kmPerKwh,
  double? missionTargetWh,
  double? missionDeliveredWh,
  double? autoStopWh,
}) {
  final eff = (efficiencyPct ?? defaultChargingEfficiencyPct) / 100;
  double? soc;
  if (sessionWh != null && startSocPct != null && capacityKwh != null && capacityKwh > 0) {
    soc = (startSocPct + (sessionWh / 1000 * eff) / capacityKwh * 100).clamp(0, 100).toDouble();
  }
  final range = (sessionWh != null && kmPerKwh != null) ? sessionWh / 1000 * eff * kmPerKwh : null;

  // Energy target: an active mission first, else the wallbox's own auto-stop.
  TargetSource? src;
  double? targetWh;
  double? doneWh;
  if (missionTargetWh != null && missionTargetWh > 0 && missionDeliveredWh != null) {
    src = TargetSource.mission;
    targetWh = missionTargetWh;
    doneWh = missionDeliveredWh;
  } else if (autoStopWh != null && autoStopWh > 0 && sessionWh != null) {
    src = TargetSource.autoStop;
    targetWh = autoStopWh;
    doneWh = sessionWh;
  }
  Duration? remaining;
  double? progress;
  if (targetWh != null && doneWh != null) {
    progress = (doneWh / targetWh).clamp(0, 1).toDouble();
    final left = targetWh - doneWh;
    if (left <= 0) {
      remaining = Duration.zero;
    } else if (powerW != null && powerW > 50) {
      remaining = Duration(seconds: (left / powerW * 3600).round());
    }
  }
  return ChargingEstimates(
    socPct: soc,
    socAssumesDefaultEfficiency: soc != null && efficiencyPct == null,
    rangeAddedKm: range,
    remaining: remaining,
    targetSource: src,
    targetWh: targetWh,
    progress: progress,
  );
}
