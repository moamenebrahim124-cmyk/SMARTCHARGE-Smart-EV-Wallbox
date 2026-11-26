import 'package:flutter/foundation.dart';

/// Processed electrical values as computed by the ESP32.
///
/// Signal chain (all on the wallbox, never in the app):
/// AC waveform → ZMPT101B / SCT-013 → signal conditioning → ESP32 ADC
/// → DSP (RMS, phase, zero-crossing) → these values → Wi-Fi → app.
///
/// Units are SI base units to avoid ambiguity:
/// volts, amperes, watts, watt-hours, hertz. A `null` field means the
/// wallbox could not produce a trustworthy value (sensor fault, no grid,
/// undefined power factor at zero current, …). The UI renders "—".
@immutable
class ElectricalMeasurements {
  const ElectricalMeasurements({
    required this.timestamp,
    this.voltage,
    this.current,
    this.power,
    this.energy,
    this.frequency,
    this.powerFactor,
  });

  final DateTime timestamp;

  /// Voltage RMS [V].
  final double? voltage;

  /// Current RMS [A].
  final double? current;

  /// Active power [W]. P = Vrms · Irms · PF (computed on the ESP32 from
  /// instantaneous v·i samples, which already includes the phase relation).
  final double? power;

  /// Session energy [Wh] — integral of active power over time.
  final double? energy;

  /// Mains frequency [Hz].
  final double? frequency;

  /// Power factor, 0…1. Undefined (null) when current is ~0.
  final double? powerFactor;

  /// Apparent power S = Vrms · Irms [VA], derived for display only.
  double? get apparentPower => (voltage != null && current != null) ? voltage! * current! : null;

  ElectricalMeasurements copyWith({
    DateTime? timestamp,
    double? voltage,
    double? current,
    double? power,
    double? energy,
    double? frequency,
    double? powerFactor,
  }) {
    return ElectricalMeasurements(
      timestamp: timestamp ?? this.timestamp,
      voltage: voltage ?? this.voltage,
      current: current ?? this.current,
      power: power ?? this.power,
      energy: energy ?? this.energy,
      frequency: frequency ?? this.frequency,
      powerFactor: powerFactor ?? this.powerFactor,
    );
  }

  static ElectricalMeasurements empty(DateTime t) => ElectricalMeasurements(timestamp: t);

  @override
  String toString() =>
      'Meas(V=$voltage, I=$current, P=$power, E=$energy, f=$frequency, PF=$powerFactor)';
}
