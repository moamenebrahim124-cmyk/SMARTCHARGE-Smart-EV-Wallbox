// Bridge between the assistant's plans and the virtual Simulator.
//
// Reads the Simulator's configuration (house profile, limit, month-to-date,
// voltage, assumptions) so the Twin plans against the same scenario the
// Simulator will run, and turns an approved plan into a [SimConfig].
// The Simulator is the ONLY execution target of the assistant.

import '../models/tariff.dart';
import '../simulator/sim_config.dart';
import 'assistant_intent.dart';
import 'charging_planner.dart';

/// Plan context for the scenario the Simulator would run.
PlanContext planContextFor(SimConfig sim, {
  required DateTime now,
  required double currentChargerSettingA,
  required ElectricityTariff tariff,
  int billingStartDay = 1,
}) =>
    PlanContext(
      now: now,
      currentChargerSettingA: currentChargerSettingA,
      tariff: tariff,
      monthToDateKwh: sim.monthToDateHouseKwh,
      billingStartDay: billingStartDay,
      nominalVoltageV: sim.nominalVoltageV,
      assumptions: sim.assumptions,
      houseLimitA: sim.houseLimitA,
      houseBaseA: sim.houseProfile.baseCurrentA,
      houseProfileLabel: 'Simulator profile "${sim.houseProfile.label}"',
      monthToDateLabel: 'Simulator setting',
    );

/// Simulator scenario for an approved plan (same inputs as the Twin prediction).
SimConfig simConfigForPlan(PlanOption o, PlanResult r, SimConfig base) {
  final g = r.goal;
  final socMode = !g.kwhMode && g.currentSocPct != null && g.batteryCapacityKwh != null;
  return SimConfig(
    chargerSettingA: o.chargerSettingA,
    assumptions: r.context.assumptions,
    nominalVoltageV: base.nominalVoltageV,
    supplyResistanceOhm: base.supplyResistanceOhm,
    houseProfile: base.houseProfile,
    houseLimitA: r.context.houseLimitA,
    monthToDateHouseKwh: o.monthToDateAtStart,
    tariff: r.context.tariff,
    vehicle: socMode
        ? SimVehicle(capacityKwh: g.batteryCapacityKwh!, startSocPct: g.currentSocPct!, targetSocPct: o.targetSocPct ?? g.targetSocPct!)
        : null,
    targetEnergyWh: socMode ? null : o.acWh,
    currentLimitA: base.currentLimitA,
    startHour: o.start.hour,
    startMinute: o.start.minute,
    startDate: o.start,
    schedule: [
      if (o.stop.at != null) SimScheduledAction(o.stop.at!.difference(o.start), SimActionKind.stopSession),
    ],
    seed: base.seed,
  );
}

/// Whitelisted assistant event → Simulator preset.
SimPreset presetFor(SimEventRequest e) => switch (e) {
      SimEventRequest.telemetryLoss => SimPreset.telemetryLoss,
      SimEventRequest.staleData => SimPreset.staleData,
      SimEventRequest.housePeakLoad => SimPreset.housePeak,
      SimEventRequest.lowVoltage => SimPreset.lowEveningVoltage,
      SimEventRequest.noisySensors => SimPreset.noisySensors,
    };
