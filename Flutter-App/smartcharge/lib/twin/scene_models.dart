import '../core/utils/formatters.dart';
import '../models/models.dart';
import '../state/app_settings.dart';
import '../state/charging_insights.dart';
import '../state/wallbox_controller.dart';
import '../widgets/twin/energy_scene.dart';
import 'insights.dart';
import 'twin_lab.dart';

/// Is real energy flowing? Only with fresh telemetry, CHARGING, the contactor
/// reported CLOSED and measurable power — never inferred from a command.
bool liveEnergyFlowing(WallboxController c) {
  final p = c.measurements.value?.power;
  return c.isLive && c.chargingStatus == ChargingStatus.charging && c.status.contactorState == ContactorState.closed && p != null && p > 50;
}

WallboxHealth healthOf(WallboxController c) {
  if (!c.isLive) return WallboxHealth.offline;
  if (c.faults.isNotEmpty || c.chargingStatus == ChargingStatus.fault) return WallboxHealth.fault;
  return switch (c.chargingStatus) {
    ChargingStatus.charging => WallboxHealth.charging,
    ChargingStatus.ready || ChargingStatus.paused => WallboxHealth.ready,
    _ => WallboxHealth.idle,
  };
}

/// Scene for the Charging tab: verified telemetry only.
SceneModel liveSceneModel(WallboxController c, ConnectionMode mode, {double? socPct}) {
  final prov = provenanceOf(c, mode);
  final power = c.isLive ? c.measurements.value?.power : null;
  final flowing = liveEnergyFlowing(c);
  return SceneModel(
    flowing: flowing,
    simulated: prov == DataProvenance.simulated,
    health: healthOf(c),
    gridOk: c.hasTelemetry && c.isLive ? c.status.gridAvailable : null,
    socFraction: socPct == null ? null : socPct / 100,
    gridLabel: !c.isLive ? 'Unknown' : (c.status.gridAvailable ? 'Online' : 'Offline'),
    wallboxLabel: !c.isLive ? (c.link.phase == LinkPhase.stale ? 'No data' : 'Offline') : c.chargingStatus.wire.replaceAll('_', ' '),
    vehicleLabel: socPct == null ? 'Battery % unknown' : 'Est. ${socPct.toStringAsFixed(0)} %',
    flowLabel: power == null ? '— kW' : Fmt.kw(power),
    qualityLabel: prov.label,
  );
}

/// Scene for the What-If Lab: the scrubbed simulation, always SIMULATED.
SceneModel labSceneModel(TwinLabState lab) {
  final s = lab.scene;
  final r = lab.selectedResult;
  final power = lab.evaluation.input?.powerW;
  final soc = s.socFraction;
  return SceneModel(
    flowing: s.flowing,
    simulated: true,
    health: s.blocked
        ? WallboxHealth.fault
        : s.flowing
            ? WallboxHealth.charging
            : (lab.evaluation.ready ? WallboxHealth.ready : WallboxHealth.idle),
    gridOk: lab.evaluation.ready ? true : null,
    socFraction: soc,
    blocked: s.blocked,
    complete: s.complete,
    gridLabel: lab.context.tariff == null ? 'No tariff' : 'Tiered tariff',
    wallboxLabel: !lab.evaluation.ready
        ? 'Needs inputs'
        : r == null || !r.applicable
            ? 'Not applicable'
            : s.blocked
                ? 'Blocked'
                : s.complete
                    ? 'Target reached'
                    : s.flowing
                        ? 'Charging (sim.)'
                        : 'Waiting (${planName(lab.selected)})',
    vehicleLabel: soc == null ? 'Battery % needed' : 'Sim. ${(soc * 100).toStringAsFixed(0)} %',
    flowLabel: power == null ? null : (s.flowing ? '${Fmt.kw(power)} sim.' : '0 kW sim.'),
    qualityLabel: 'SIMULATED',
  );
}
