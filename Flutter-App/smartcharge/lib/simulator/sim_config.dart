// Virtual wallbox configuration and scenario presets.
//
// ISOLATION: everything under lib/simulator/ may import only models/, domain/,
// the WallboxService interface and the mock session recorder. It must never
// import the ESP32 / cloud services, the physical command gate, the DI root or
// the Digital Twin (enforced by test/sim_isolation_test.dart).

import '../domain/charging_math.dart';
import '../models/tariff.dart';
import 'egypt_house_profile.dart';
import 'uci_house_profile.dart';

/// Simulated household base load (besides the EV), by time of day.
enum HouseProfile {
  quiet('Quiet · ~3 A'),
  typical('Typical day'),
  eveningPeak('Strong evening peak'),

  /// Real median daily profile of another household (UCI dataset, public data).
  uciMedian('UCI household · public data'),

  /// Egypt-adapted household load model (Run 4): MODELED from Cairo weather,
  /// Friday/Saturday weekend, evening peak; uncalibrated unless bills exist.
  egyptModel('Egypt model · modeled');

  const HouseProfile(this.label);
  final String label;

  /// Base house current [A] at local [t] (no noise).
  double baseCurrentA(DateTime t) {
    final h = t.hour + t.minute / 60;
    switch (this) {
      case HouseProfile.quiet:
        return 3;
      case HouseProfile.typical:
        if (h < 6) return 2;
        if (h < 9) return 6;
        if (h < 17) return 4;
        if (h < 22) return 12;
        return 5;
      case HouseProfile.eveningPeak:
        if (h < 6) return 3;
        if (h < 17) return 6;
        if (h < 23) return 26;
        return 8;
      case HouseProfile.uciMedian:
        return uciHouseQuarterHourA[(t.hour * 4 + t.minute ~/ 15) % 96];
      case HouseProfile.egyptModel:
        // Friday (5) / Saturday (6) are the Egyptian weekend.
        final table = (t.weekday == DateTime.friday || t.weekday == DateTime.saturday) ? egyptWeekendKw : egyptWeekdayKw;
        final kw = table[t.month - 1][(t.hour * 4 + t.minute ~/ 15) % 96];
        return kw * 1000 / (220 * 0.88);
    }
  }
}

/// Vehicle data — exists ONLY if the user enters it (the box has no vehicle
/// communication and cannot read SoC or capacity).
class SimVehicle {
  const SimVehicle({required this.capacityKwh, required this.startSocPct, required this.targetSocPct});
  final double capacityKwh;
  final double startSocPct;
  final double targetSocPct;

  double get batteryWhNeeded => (targetSocPct - startSocPct).clamp(0, 100) / 100 * capacityKwh * 1000;
}

/// Something that happens at a sim-time offset from the start of the run.
enum SimActionKind {
  houseSpike,
  linkLoss,
  staleTelemetry,
  voltageOverride,

  /// Stop the session (a plan's "stop time" condition).
  stopSession,

  /// Power outage (scheduled load-shedding or unscheduled) for [duration];
  /// [value] > 0 = voltage surge (V) for 3 s when the supply returns.
  gridOutage,
}

class SimScheduledAction {
  const SimScheduledAction(this.at, this.kind, {this.value = 0, this.duration = Duration.zero, this.slewVPerMin});
  final Duration at;
  final SimActionKind kind;

  /// Amps for a house spike, volts for a voltage override.
  final double value;
  final Duration duration;
  final double? slewVPerMin;
}

class SimConfig {
  const SimConfig({
    this.chargerSettingA = ChargerSetting.typicalA,
    this.assumptions = const ChargingAssumptions(),
    this.nominalVoltageV = 230,
    this.supplyResistanceOhm = 0.09,
    this.houseProfile = HouseProfile.typical,
    this.houseLimitA = 40,
    this.monthToDateHouseKwh = 180,
    this.tariff = ElectricityTariff.egyptCurrentApprox,
    this.vehicle,
    this.targetEnergyWh,
    this.noisePct = 0,
    this.driftPctPerHour = 0,
    this.currentLimitA = 20,
    this.startHour = 21,
    this.startMinute = 0,
    this.startDate,
    this.schedule = const [],
    this.seed = 7,
  });

  /// Manual setting on the PORTABLE charger (the box never commands current).
  final double chargerSettingA;
  final ChargingAssumptions assumptions;
  final double nominalVoltageV;
  final double supplyResistanceOhm;
  final HouseProfile houseProfile;

  /// House main limit for load management.
  final double houseLimitA;

  /// Household kWh this billing month (besides the EV) at the start of the run.
  final double monthToDateHouseKwh;
  final ElectricityTariff tariff;
  final SimVehicle? vehicle;

  /// AC energy the vehicle accepts before it stops drawing (when no vehicle data).
  final double? targetEnergyWh;

  /// Sensor noise σ, % of reading.
  final double noisePct;

  /// Current-channel gain drift, % per sim hour.
  final double driftPctPerHour;

  /// Software overcurrent cutoff of the wallbox (as SET_CONFIG currentLimitA).
  final double currentLimitA;
  final int startHour;
  final int startMinute;

  /// Calendar day of the sim clock start (null = the engine's day). Lets a
  /// planned session start on its planned date (e.g. tomorrow, next month).
  final DateTime? startDate;
  final List<SimScheduledAction> schedule;
  final int seed;

  /// AC (wall) energy the vehicle will take, or null = until stopped.
  double? get targetAcWh {
    final v = vehicle;
    if (v != null) return ChargingMath.acWhForBattery(v.batteryWhNeeded, assumptions.chargerEfficiency);
    return targetEnergyWh;
  }

  SimConfig copyWith({
    double? chargerSettingA,
    ChargingAssumptions? assumptions,
    HouseProfile? houseProfile,
    double? houseLimitA,
    double? monthToDateHouseKwh,
    ElectricityTariff? tariff,
    double? noisePct,
    double? driftPctPerHour,
    double? targetEnergyWh,
  }) =>
      SimConfig(
        chargerSettingA: chargerSettingA ?? this.chargerSettingA,
        assumptions: assumptions ?? this.assumptions,
        nominalVoltageV: nominalVoltageV,
        supplyResistanceOhm: supplyResistanceOhm,
        houseProfile: houseProfile ?? this.houseProfile,
        houseLimitA: houseLimitA ?? this.houseLimitA,
        monthToDateHouseKwh: monthToDateHouseKwh ?? this.monthToDateHouseKwh,
        tariff: tariff ?? this.tariff,
        vehicle: vehicle,
        targetEnergyWh: targetEnergyWh ?? this.targetEnergyWh,
        noisePct: noisePct ?? this.noisePct,
        driftPctPerHour: driftPctPerHour ?? this.driftPctPerHour,
        currentLimitA: currentLimitA,
        startHour: startHour,
        startMinute: startMinute,
        startDate: startDate,
        schedule: schedule,
        seed: seed,
      );
}

/// Ready-made scenarios. Each auto-starts a session (virtual card + START).
enum SimPreset {
  normal16('Normal 16 A session'),
  normal20('Normal 20 A session'),
  lowEveningVoltage('Low evening voltage (~200 V): charges normally'),
  housePeak('House peak load triggers pause'),
  telemetryLoss('Telemetry loss'),
  staleData('Stale data'),
  noisySensors('Noisy sensors'),

  // ── Egyptian grid behaviour (Run 4, all SIMULATED) ──
  egyptSummerEvening('Egypt summer evening: AC load + sag (~205 V)'),
  egyptUndervoltageDip('Egypt dip < 195 V for 6 min → pause, auto-resume'),
  egyptBrownout('Egypt brownout → pause < 195 V, then VA-Protector trip (190 V)'),
  egyptOutage('Egypt power outage 90 min → restore'),
  egyptSurgeOnRestore('Egypt outage → surge on restore (265 V)');

  const SimPreset(this.label);
  final String label;

  static const _car = SimVehicle(capacityKwh: 40, startSocPct: 50, targetSocPct: 80);

  SimConfig get config => switch (this) {
        SimPreset.normal16 => const SimConfig(vehicle: _car),
        SimPreset.normal20 => const SimConfig(vehicle: _car, chargerSettingA: 20),
        SimPreset.lowEveningVoltage => const SimConfig(
            vehicle: _car,
            startHour: 19,
            startMinute: 30,
            // Run 6: ~200 V at the box is above the 195 V undervoltage threshold → no pause.
            schedule: [SimScheduledAction(Duration(minutes: 1), SimActionKind.voltageOverride, value: 203, slewVPerMin: 1.5)],
          ),
        SimPreset.housePeak => const SimConfig(
            vehicle: _car,
            houseProfile: HouseProfile.quiet,
            startHour: 18,
            startMinute: 30,
            schedule: [
              SimScheduledAction(Duration(minutes: 20), SimActionKind.houseSpike, value: 28, duration: Duration(minutes: 25)),
            ],
          ),
        SimPreset.telemetryLoss => const SimConfig(
            vehicle: _car,
            schedule: [SimScheduledAction(Duration(minutes: 10), SimActionKind.linkLoss, duration: Duration(minutes: 5))],
          ),
        SimPreset.staleData => const SimConfig(
            vehicle: _car,
            schedule: [SimScheduledAction(Duration(minutes: 10), SimActionKind.staleTelemetry, duration: Duration(minutes: 3))],
          ),
        SimPreset.noisySensors => const SimConfig(vehicle: _car, noisePct: 3, driftPctPerHour: 2),
        SimPreset.egyptSummerEvening => SimConfig(
            vehicle: _car,
            nominalVoltageV: 220,
            houseProfile: HouseProfile.egyptModel,
            startDate: DateTime(2026, 7, 15),
            startHour: 21,
            // Run 6: the feeder sags to ~208 V → ~205 V at the box (Egyptian evening 200–210 V charges normally).
            schedule: const [SimScheduledAction(Duration(minutes: 2), SimActionKind.voltageOverride, value: 208, slewVPerMin: 2)],
          ),
        SimPreset.egyptUndervoltageDip => SimConfig(
            vehicle: _car,
            nominalVoltageV: 220,
            houseProfile: HouseProfile.egyptModel,
            startDate: DateTime(2026, 8, 3),
            startHour: 20,
            // Source 194 V (above the 190 V VA-Protector trip) → < 195 V at the box for minutes:
            // pause after 10 s; back to 220 V → >= 200 V for 30 s + min switch interval → resume.
            schedule: const [
              SimScheduledAction(Duration(minutes: 2), SimActionKind.voltageOverride, value: 194, slewVPerMin: 20),
              SimScheduledAction(Duration(minutes: 8), SimActionKind.voltageOverride, value: 220, slewVPerMin: 20),
            ],
          ),
        SimPreset.egyptBrownout => SimConfig(
            vehicle: _car,
            nominalVoltageV: 220,
            houseProfile: HouseProfile.egyptModel,
            startDate: DateTime(2026, 8, 3),
            startHour: 20,
            schedule: const [
              SimScheduledAction(Duration(minutes: 3), SimActionKind.voltageOverride, value: 186, slewVPerMin: 4),
              SimScheduledAction(Duration(minutes: 25), SimActionKind.voltageOverride, value: 220, slewVPerMin: 10),
            ],
          ),
        SimPreset.egyptOutage => SimConfig(
            vehicle: _car,
            nominalVoltageV: 220,
            houseProfile: HouseProfile.egyptModel,
            startDate: DateTime(2026, 7, 20),
            startHour: 22,
            schedule: const [SimScheduledAction(Duration(minutes: 15), SimActionKind.gridOutage, duration: Duration(minutes: 90))],
          ),
        SimPreset.egyptSurgeOnRestore => SimConfig(
            vehicle: _car,
            nominalVoltageV: 220,
            houseProfile: HouseProfile.egyptModel,
            startDate: DateTime(2026, 7, 20),
            startHour: 22,
            schedule: const [
              SimScheduledAction(Duration(minutes: 10), SimActionKind.gridOutage, duration: Duration(minutes: 20), value: 265),
            ],
          ),
      };
}
