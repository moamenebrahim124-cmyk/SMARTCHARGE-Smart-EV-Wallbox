// Maps the live-run state to what the Twin scene animates (Demo Mode).
// Every animation is driven by simulated values, never a decorative loop:
//   power   → energy-flow speed and brightness (0 W = no flow)
//   SoC     → battery fill (estimated, from the user-entered start)
//   phase   → wallbox status light
//   events  → flicker (sag), dimming (outage), red alert pulse (fault)
//   speed   → all animation rates (1× … 600×)
//
// Pure Dart (unit-tested).

import 'dart:math' as math;

import 'twin_run.dart';

enum StatusLight { idle, authorized, charging, paused, fault, off }

class RunVisuals {
  const RunVisuals({
    required this.light,
    required this.flowSpeed,
    required this.flowBrightness,
    required this.socFill,
    required this.flicker,
    required this.dim,
    required this.alertPulse,
    required this.safetyStop,
    required this.timeScale,
  });

  final StatusLight light;

  /// Particle speed along the cable, cable lengths per second (0 = stopped).
  final double flowSpeed;

  /// 0…1 glow of the energy path.
  final double flowBrightness;

  /// 0…1 battery fill (null = no SoC entered).
  final double? socFill;
  final bool flicker;
  final bool dim;
  final bool alertPulse;
  final bool safetyStop;

  /// Multiplier applied to every animation for the time acceleration.
  final double timeScale;

  bool get flowing => flowSpeed > 0;
}

/// Animation-rate multiplier for a time acceleration: grows with speed but
/// stays watchable (1× → 1, 10× → 1.5, 60× → 1.9, 600× → 2.4).
double animationScaleFor(int speed) => speed <= 1 ? 1.0 : 1 + 0.5 * math.log(speed) / math.ln10;

/// Design power at 20 A × 230 V; flow speed is relative to it.
const designPowerW = 4600.0;

RunVisuals visualsFor({
  required RunPhase phase,
  required double powerW,
  double? socPct,
  int speed = 1,
  bool voltageSag = false,
}) {
  final scale = animationScaleFor(speed);
  final p = powerW.isNaN ? 0.0 : powerW.clamp(0, designPowerW * 1.3).toDouble();
  final energized = p >= 50 && (phase == RunPhase.charging || phase == RunPhase.fault);
  final rel = p / designPowerW;
  return RunVisuals(
    light: switch (phase) {
      RunPhase.idle || RunPhase.finished || RunPhase.stopped => StatusLight.idle,
      RunPhase.authorizing => StatusLight.authorized,
      RunPhase.charging => StatusLight.charging,
      RunPhase.paused => StatusLight.paused,
      RunPhase.fault => StatusLight.fault,
      RunPhase.gridLost => StatusLight.off,
    },
    flowSpeed: energized ? (0.25 + 0.75 * rel) * scale : 0,
    flowBrightness: energized ? (0.35 + 0.65 * rel).clamp(0, 1).toDouble() : 0,
    socFill: socPct == null ? null : (socPct / 100).clamp(0, 1).toDouble(),
    flicker: voltageSag && phase != RunPhase.gridLost,
    dim: phase == RunPhase.gridLost,
    alertPulse: phase == RunPhase.fault,
    safetyStop: phase == RunPhase.fault,
    timeScale: scale,
  );
}
