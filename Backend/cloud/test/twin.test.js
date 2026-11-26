// Digital Twin + mission engine (pure functions).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { diagnose } from '../lib/diagnosis.js';
import {
  canTransition, evaluateMission, nextLocalTime, parseHHMM, resolveMission, validateProfile, validateSpec,
} from '../lib/missions.js';
import { assessTelemetry } from '../lib/telemetry.js';
import { compareStrategies, inWindow, localMinuteOfDay, simulatePlan } from '../lib/twin.js';
import { T0, frame } from './fixtures.js';

const H = 3600000;
const TZ = 180;

const live = (f = frame()) => assessTelemetry({ last_seen: new Date(T0 - 2000).toISOString(), telemetry: f }, T0);

const base = {
  startMs: T0, tzOffsetMin: TZ, powerW: 2000, powerBasis: 'USER', targetWh: 10000, deadlineMs: T0 + 10 * H,
  window: null, tariff: null, voltageV: 230, chargerLimitA: 16, house: null, uncertaintyPct: 0, stepMin: 5,
};

test('twin: NOW strategy delivers target energy at constant power and labels results SIMULATED', () => {
  const r = simulatePlan({ ...base, strategy: 'NOW' });
  assert.equal(r.label, 'SIMULATED');
  assert.equal(r.feasible, true);
  assert.equal(r.deliveredWh, 10000);
  assert.equal(r.completionMs, T0 + 5 * H); // 10 kWh / 2 kW
  assert.equal(r.chargingMinutes, 300);
  assert.equal(r.estimatedCost, null, 'no tariff → no invented cost');
});

test('twin: deadline too early → infeasible with shortfall; deadline in the past rejected', () => {
  const r = simulatePlan({ ...base, strategy: 'NOW', deadlineMs: T0 + 2 * H });
  assert.equal(r.feasible, false);
  assert.equal(r.reason, 'TARGET_NOT_REACHED_BEFORE_DEADLINE');
  assert.equal(r.shortfallWh, 6000);
  assert.equal(simulatePlan({ ...base, strategy: 'NOW', deadlineMs: T0 - 1 }).reason, 'DEADLINE_IN_PAST');
  assert.equal(simulatePlan({ ...base, strategy: 'NOW', powerW: 0 }).reason, 'NO_POWER_ESTIMATE');
});

test('twin: WINDOW only charges inside the local window (across midnight)', () => {
  // Local 23:00 now; window 01:00–06:00 local.
  const r = simulatePlan({ ...base, strategy: 'WINDOW', window: { startMin: 60, endMin: 360 } });
  assert.equal(r.feasible, true);
  for (const s of r.segments) {
    assert.ok(inWindow(localMinuteOfDay(s.startMs, TZ), { startMin: 60, endMin: 360 }));
  }
  assert.equal(r.startMs, T0 + 2 * H); // 01:00 local
  assert.equal(r.completionMs, T0 + 7 * H);
  assert.ok(inWindow(30, { startMin: 1380, endMin: 360 }) && !inWindow(700, { startMin: 1380, endMin: 360 }));
});

test('twin: CHEAPEST needs a TOU tariff and minimises cost; never offered on a flat tariff', () => {
  const flat = { type: 'FLAT', pricePerKwh: 1, currency: 'EGP' };
  assert.equal(simulatePlan({ ...base, strategy: 'CHEAPEST', tariff: flat }).reason, 'NO_TIME_OF_USE_TARIFF');
  const tou = { type: 'TOU', currency: 'EGP', periods: [{ startMin: 0, endMin: 360, pricePerKwh: 0.5 }, { startMin: 360, endMin: 0, pricePerKwh: 2 }] };
  const cmp = compareStrategies({ ...base, tariff: tou }, ['NOW', 'CHEAPEST']);
  const now = cmp.results.find((r) => r.strategy === 'NOW');
  const cheap = cmp.results.find((r) => r.strategy === 'CHEAPEST');
  assert.ok(cheap.feasible && now.feasible);
  assert.ok(cheap.estimatedCost < now.estimatedCost);
  assert.equal(cheap.estimatedCost, 5); // 10 kWh × 0.5 (00:00–06:00 local = 6 h cheap > 5 h needed)
  assert.equal(cmp.recommended, 'CHEAPEST');
  assert.match(cmp.notes[0], /lowest estimated energy cost/);
});

test('twin: boundary — exact fit to deadline, uncertainty band, overcurrent and house headroom', () => {
  const exact = simulatePlan({ ...base, strategy: 'NOW', deadlineMs: T0 + 5 * H });
  assert.equal(exact.feasible, true);
  const band = simulatePlan({ ...base, strategy: 'NOW', uncertaintyPct: 20, deadlineMs: T0 + 5.5 * H });
  assert.equal(band.feasible, true);
  assert.equal(band.completionBand.worstCaseFeasible, false, 'low-power case misses the deadline');
  assert.ok(band.completionBand.earliestMs < band.completionMs);
  const over = simulatePlan({ ...base, strategy: 'NOW', powerW: 5000 }); // 21.7 A > 16 A
  assert.equal(over.feasible, false);
  assert.match(over.violations[0], /OVERCURRENT/);
  const house = simulatePlan({ ...base, strategy: 'NOW', house: { limitA: 20, loadA: 15 } });
  assert.equal(house.feasible, false);
  assert.match(house.violations[0], /load manager/);
  assert.equal(house.deliveredWh, 0);
});

test('mission spec validation rejects malformed and unknown fields', () => {
  assert.equal(validateSpec({ goal: 'DEPART_BY', departureLocal: '07:00', targetEnergyKwh: 10 }).ok, true);
  assert.equal(validateSpec({ goal: 'FLY' }).ok, false);
  assert.equal(validateSpec({ goal: 'DEPART_BY', departureLocal: '7am' }).ok, false);
  assert.equal(validateSpec({ goal: 'DEPART_BY', targetSocPct: 140 }).ok, false);
  assert.equal(validateSpec({ goal: 'ESTIMATE', deviceId: 'WB-002' }).ok, false, 'no device id from the model');
  assert.equal(validateSpec(null).ok, false);
  assert.equal(parseHHMM('24:00'), null);
  assert.equal(parseHHMM('07:05'), 425);
});

test('mission resolution: departure → next local occurrence; missing inputs listed, never invented', () => {
  assert.equal(nextLocalTime(7 * 60, T0, TZ), T0 + 8 * H); // 23:00 → 07:00 next day
  const profile = validateProfile({ tzOffsetMin: TZ }).profile;
  const r = resolveMission({ goal: 'DEPART_BY', departureLocal: '07:00', targetSocPct: 80 }, { now: T0, profile, assessment: null, history: null });
  assert.equal(r.ok, false);
  assert.ok(r.missing.includes('batteryCapacityKwh'));
  assert.ok(r.missing.includes('currentSocPct'));
  assert.ok(r.missing.some((m) => m.startsWith('assumedPowerW')));
  const c = resolveMission({ goal: 'DEPART_BY', targetSocPct: 50, currentSocPct: 60, batteryCapacityKwh: 60, assumedPowerW: 2000 }, { now: T0, profile, assessment: null });
  assert.ok(c.errors.some((e) => /above the current/.test(e)), 'contradiction detected');
  assert.ok(c.missing.includes('departureLocal'));
  const both = resolveMission({ goal: 'ESTIMATE', targetSocPct: 80, targetEnergyKwh: 5, assumedPowerW: 2000 }, { now: T0, profile });
  assert.ok(both.errors.length);
});

test('mission resolution: SoC target → wall energy with stated efficiency assumption; live power used when charging', () => {
  const profile = validateProfile({ tzOffsetMin: TZ, vehicle: { batteryCapacityKwh: 50 } }).profile;
  const r = resolveMission({ goal: 'DEPART_BY', departureLocal: '07:00', targetSocPct: 80, currentSocPct: 35 }, { now: T0, profile, assessment: live() });
  assert.equal(r.ok, true);
  assert.equal(Math.round(r.resolved.targetWh), 25000); // 50 kWh × 45 % / 0.9
  assert.equal(r.resolved.powerBasis, 'MEASURED_REAL');
  assert.equal(r.resolved.powerW, 2300);
  assert.ok(r.assumptions.some((a) => /efficiency assumed 90/.test(a)));
  // Simulated meter → labelled as such, never as REAL.
  const sim = live(frame({ device: { ...frame().device, source: 'SIMULATED', hw: { measurement: 'SIMULATED' } } }));
  assert.equal(resolveMission({ goal: 'ESTIMATE', targetEnergyKwh: 5 }, { now: T0, profile, assessment: sim }).resolved.powerBasis, 'MEASURED_SIMULATED');
});

test('mission lifecycle transitions', () => {
  assert.ok(canTransition('AWAITING_APPROVAL', 'ACTIVE'));
  assert.ok(canTransition('ACTIVE', 'NEEDS_INTERVENTION'));
  assert.ok(!canTransition('DRAFT', 'ACTIVE'));
  assert.ok(!canTransition('COMPLETED', 'ACTIVE'));
  assert.ok(!canTransition('CANCELLED', 'ACTIVE'));
});

test('monitoring: energy across sessions, completion, stale telemetry, faults, deadline', () => {
  const m = { status: 'ACTIVE', resolved: { targetWh: 3000, deadlineMs: T0 + 8 * H, powerW: 2300 }, progress: { deliveredWh: 0, lastSessionId: 'S1', lastSessionWh: 1200 } };
  const a1 = live(frame({ session: { id: 'S1', energyWh: 2200 } }));
  const r1 = evaluateMission(m, a1, T0);
  assert.equal(r1.status, undefined);
  assert.equal(r1.progress.deliveredWh, 1000);
  const r2 = evaluateMission({ ...m, progress: r1.progress }, live(frame({ session: { id: 'S2', energyWh: 2500 } })), T0);
  assert.equal(r2.status, 'COMPLETED');
  const stale = assessTelemetry({ last_seen: new Date(T0 - 10 * 60000).toISOString(), telemetry: frame() }, T0);
  assert.equal(evaluateMission(m, stale, T0).status, 'NEEDS_INTERVENTION');
  assert.equal(evaluateMission(m, stale, T0).reason, 'TELEMETRY_STALE');
  assert.equal(evaluateMission(m, assessTelemetry(null, T0), T0).reason, 'TELEMETRY_STALE');
  const fault = live(frame({ charging: { state: 'FAULT', contactor: 'OPEN', faults: ['OVERCURRENT'] } }));
  assert.equal(evaluateMission(m, fault, T0).reason, 'FAULT:OVERCURRENT');
  assert.equal(evaluateMission(m, a1, T0 + 9 * H).reason, 'DEADLINE_MISSED');
  assert.equal(evaluateMission({ ...m, status: 'PAUSED' }, a1, T0), null);
});

test('telemetry assessment separates LIVE/STALE/OFFLINE and REAL/UNVERIFIED/SIMULATED; house load only from a real CT', () => {
  assert.equal(live().freshness, 'LIVE');
  assert.equal(live().measurementProvenance, 'REAL');
  assert.equal(assessTelemetry(null, T0).freshness, 'OFFLINE');
  assert.equal(assessTelemetry({ last_seen: new Date(T0 - 60000).toISOString(), telemetry: frame() }, T0).freshness, 'STALE');
  const nominal = live(frame({ device: { ...frame().device, hw: { measurement: 'REAL', currentCal: 'NOMINAL' } } }));
  assert.equal(nominal.measurementProvenance, 'UNVERIFIED');
  const simHouse = live(frame({ loadManagement: { state: 'OK', houseCurrentA: 12, limitA: 40, source: 'SIMULATED' } }));
  assert.equal(simHouse.loadManagement.realDataAvailable, false);
  const realHouse = live(frame({ loadManagement: { state: 'OK', houseCurrentA: 12, limitA: 40, source: 'CT' } }));
  assert.equal(realHouse.loadManagement.realDataAvailable, true);
});

test('diagnosis: classifications and never "healthy"', () => {
  const clean = diagnose(live());
  assert.equal(clean.findings.length, 0);
  assert.match(clean.disclaimer, /does not verify the physical/);
  const f = diagnose(live(frame({ charging: { state: 'FAULT', contactor: 'FAULT', faults: ['CONTACTOR', 'RFID_READER'] } })));
  assert.equal(f.findings.find((x) => x.code === 'CONTACTOR').classification, 'HARDWARE_INSPECTION_REQUIRED');
  assert.equal(f.findings.find((x) => x.code === 'RFID_READER').classification, 'CONFIRMED_FAULT');
  const offset = diagnose(live(frame({ charging: { state: 'IDLE', contactor: 'OPEN', faults: [] }, measurements: { currentA: 1.2, voltageV: 230 } })));
  const c = offset.findings.find((x) => x.code === 'CURRENT_WITH_CONTACTOR_OPEN');
  assert.equal(c.classification, 'INSUFFICIENT_EVIDENCE', 'contactor not wired → cannot conclude welding');
  const sim = diagnose(live(frame({ device: { ...frame().device, hw: { measurement: 'SIMULATED' } } })));
  assert.ok(sim.findings.some((x) => x.code === 'SIMULATED_METER'));
  assert.equal(diagnose(assessTelemetry(null, T0)).findings[0].code, 'NO_TELEMETRY');
  const stop = diagnose(live(), [{ at: T0, kind: 'STATE', from: 'CHARGING', to: 'GRID_OFF' }]);
  assert.equal(stop.findings.find((x) => x.code === 'LAST_STOP').classification, 'CONFIRMED_FAULT');
});
