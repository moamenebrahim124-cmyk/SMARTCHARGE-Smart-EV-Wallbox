import 'dart:math' as math;

import '../../core/constants/brand.dart';
import '../../models/electrical_measurements.dart';

/// Physically consistent single-phase AC model used by the simulator.
///
/// Mirrors what the ESP32 would compute from the ZMPT101B / SCT-013
/// waveforms. Values are never generated independently:
/// * Source voltage wanders slowly (Ornstein–Uhlenbeck), terminal voltage
///   sags with load through the supply impedance: V = Vs − I·R.
/// * Vehicle current follows a first-order ramp toward its demand.
/// * PF depends on load (onboard-charger PFC is less effective at light load).
/// * P = Vrms · Irms · PF, and energy integrates P over the real elapsed time.
/// * Frequency stays near 50 Hz with small realistic drift.
class ElectricalModel {
  ElectricalModel({math.Random? random, this.supplyResistance = 0.09}) : _rng = random ?? math.Random();

  final math.Random _rng;

  /// Ω — service cable + wiring impedance seen at the outlet.
  final double supplyResistance;

  double _sourceV = 231.0;
  double _freq = HardwareSpec.nominalFrequency;
  double _current = 0;
  double _ripple = 0;

  bool gridAvailable = true;
  bool voltageSensorOk = true;
  bool currentSensorOk = true;

  /// Session energy accumulator [Wh]. Reset by the session owner.
  double energyWh = 0;

  double get trueCurrent => _current;

  /// Open-circuit source voltage (before the I·R drop). Exposed for tests.
  double get sourceVoltage => _sourceV;

  void resetEnergy([double value = 0]) => energyWh = value;

  /// Start from a steady load (used when resuming an in-progress session).
  void primeCurrent(double amps) => _current = amps;

  double _gauss() {
    // Box–Muller.
    final u1 = math.max(_rng.nextDouble(), 1e-12);
    final u2 = _rng.nextDouble();
    return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2);
  }

  double _ou(double x, double mu, double theta, double sigma, double dt) =>
      x + theta * (mu - x) * dt + sigma * math.sqrt(dt) * _gauss();

  /// Advance the model by [dt] and return what the ESP32 would report.
  ///
  /// [demandA] is the current the vehicle wants to draw; it only flows when
  /// [contactorClosed] and the grid is present.
  ElectricalMeasurements step({
    required Duration dt,
    required DateTime now,
    required bool contactorClosed,
    required double demandA,
  }) {
    final s = dt.inMicroseconds / 1e6;

    _sourceV = _ou(_sourceV, 231.0, 0.03, 0.30, s).clamp(222.0, 240.0);
    _freq = _ou(_freq, HardwareSpec.nominalFrequency, 0.25, 0.012, s).clamp(49.85, 50.15);

    final flowing = gridAvailable && contactorClosed;
    if (!flowing) {
      _current = 0; // contactor open: current stops immediately
      _ripple = 0;
    } else {
      const tau = 2.5; // s — onboard charger soft-start / ramp
      final alpha = 1 - math.exp(-s / tau);
      _current += (demandA - _current) * alpha;
      _ripple = _ou(_ripple, 0, 1.2, 0.06, s);
    }
    final i = flowing ? math.max(0.0, _current + _ripple * math.min(1.0, _current / 4)) : 0.0;

    if (!gridAvailable) {
      // No waveform: ESP32 reads ~0 V, sees no zero crossings.
      return ElectricalMeasurements(
        timestamp: now,
        voltage: voltageSensorOk ? 0 : null,
        current: currentSensorOk ? 0 : null,
        power: 0,
        energy: energyWh,
        frequency: null,
        powerFactor: null,
      );
    }

    final v = _sourceV - i * supplyResistance;
    final double? pf = i < 0.1 ? null : (0.995 - 0.22 * math.exp(-i / 2.2) + 0.002 * _gauss()).clamp(0.5, 0.999);
    final p = i < 0.1 ? 0.0 : v * i * pf!;

    final measurable = voltageSensorOk && currentSensorOk;
    if (measurable) energyWh += p * s / 3600.0;

    return ElectricalMeasurements(
      timestamp: now,
      voltage: voltageSensorOk ? v : null,
      current: currentSensorOk ? i : null,
      power: measurable ? p : null,
      energy: energyWh,
      frequency: voltageSensorOk ? _freq : null,
      powerFactor: measurable ? pf : null,
    );
  }
}
