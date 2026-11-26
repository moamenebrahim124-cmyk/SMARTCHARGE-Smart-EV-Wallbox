// Shared deterministic charging math — the ONE place where power, energy,
// duration and session cost are calculated. Used by the virtual wallbox
// (Simulator), the session forecast (Digital Twin) and the comparison layer.
// No widget computes any of these itself.
//
// Pure Dart: no Flutter, no services, no I/O.

import 'dart:math' as math;

import '../models/tariff.dart';

/// Modelling assumptions. Configurable and always shown to the user.
class ChargingAssumptions {
  const ChargingAssumptions({
    this.powerFactor = defaultPowerFactor,
    this.chargerEfficiency = defaultEfficiency,
    this.taperEnabled = false,
    this.taperStartSocPct = 80,
  });

  static const defaultPowerFactor = 0.98;
  static const defaultEfficiency = 0.90;

  /// Power factor applied to simulated telemetry.
  final double powerFactor;

  /// Grid → battery efficiency of the portable charger + vehicle.
  final double chargerEfficiency;

  /// Optional end-of-charge taper (simulation only, approximate).
  final bool taperEnabled;
  final double taperStartSocPct;

  ChargingAssumptions copyWith({double? powerFactor, double? chargerEfficiency, bool? taperEnabled}) => ChargingAssumptions(
        powerFactor: powerFactor ?? this.powerFactor,
        chargerEfficiency: chargerEfficiency ?? this.chargerEfficiency,
        taperEnabled: taperEnabled ?? this.taperEnabled,
        taperStartSocPct: taperStartSocPct,
      );

  List<String> describe() => [
        'Power factor ${powerFactor.toStringAsFixed(2)} (assumed, simulated telemetry).',
        'Charger efficiency grid → battery ${(chargerEfficiency * 100).toStringAsFixed(0)} % (assumed).',
        if (taperEnabled)
          'End-of-charge taper above ${taperStartSocPct.toStringAsFixed(0)} % SoC — APPROXIMATE, simulation only.',
      ];

  @override
  bool operator ==(Object other) =>
      other is ChargingAssumptions &&
      other.powerFactor == powerFactor &&
      other.chargerEfficiency == chargerEfficiency &&
      other.taperEnabled == taperEnabled &&
      other.taperStartSocPct == taperStartSocPct;
  @override
  int get hashCode => Object.hash(powerFactor, chargerEfficiency, taperEnabled, taperStartSocPct);
}

/// Portable charger: the current is set MANUALLY on the charger. The wallbox
/// can only switch it ON/OFF; it never commands a current.
class ChargerSetting {
  ChargerSetting._();
  static const designMaxA = 20.0;
  static const typicalA = 16.0;
  static double clamp(double a) => a.clamp(6.0, designMaxA).toDouble();
}

class ChargingMath {
  ChargingMath._();

  /// Active power P = V × I × PF [W].
  static double activePowerW(double voltageV, double currentA, double powerFactor) =>
      voltageV * currentA * powerFactor;

  /// Energy [Wh] of a constant power over [dt].
  static double energyWh(double powerW, Duration dt) => powerW * dt.inMicroseconds / 3.6e9;

  /// Time to deliver [energyWh] at constant [powerW]; null when power ≤ 0.
  static Duration? durationFor(double energyWh, double powerW) {
    if (!(powerW > 0) || energyWh <= 0) return energyWh <= 0 ? Duration.zero : null;
    return Duration(microseconds: (energyWh / powerW * 3.6e9).round());
  }

  /// AC (wall) energy → energy stored in the battery.
  static double batteryWh(double acWh, double efficiency) => acWh * efficiency;

  /// Battery energy needed → AC (wall) energy.
  static double acWhForBattery(double batteryWh, double efficiency) => efficiency > 0 ? batteryWh / efficiency : batteryWh;

  /// Session cost [EGP] = bill with the session − bill without it, for the
  /// month-to-date household consumption at the start of the session.
  static double sessionCostEgp(ElectricityTariff tariff, {required double monthToDateKwh, required double sessionWh}) =>
      tariff.sessionCost(monthToDateKwh: monthToDateKwh, sessionKwh: sessionWh / 1000);

  /// Tier limits (kWh/month) crossed when going from [fromKwh] to [toKwh].
  static List<double> tiersCrossed(ElectricityTariff tariff, double fromKwh, double toKwh) => [
        for (final b in tariff.brackets)
          if (b.upToKwh != null && fromKwh <= b.upToKwh! && toKwh > b.upToKwh!) b.upToKwh!,
      ];

  /// Approximate taper: full current up to [startSocPct], then linear down to
  /// 20 % of the setting at 100 % SoC. Returns a factor in (0, 1].
  static double taperFactor(double socPct, double startSocPct) {
    if (socPct <= startSocPct) return 1;
    final f = 1 - 0.8 * (socPct - startSocPct) / math.max(1e-9, 100 - startSocPct);
    return f.clamp(0.2, 1.0).toDouble();
  }
}
