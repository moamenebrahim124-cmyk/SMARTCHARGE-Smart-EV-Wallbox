// Charging missions — validation, resolution against live data, lifecycle and
// monitoring. Pure functions; persistence lives in lib/mission_store.js.
//
// A mission is advisory for starting: this wallbox cannot start charging
// remotely (START needs a local RFID tap). A mission tracks delivered energy
// against a target/deadline and asks for intervention when the plan breaks.
import { STALE_LIMIT_MS } from './telemetry.js';
import { compareStrategies } from './twin.js';

export const STATUSES = [
  'DRAFT', 'VALIDATED', 'SIMULATED', 'AWAITING_APPROVAL', 'ACTIVE',
  'PAUSED', 'NEEDS_INTERVENTION', 'COMPLETED', 'FAILED', 'CANCELLED',
];
export const TERMINAL = new Set(['COMPLETED', 'FAILED', 'CANCELLED']);
const TRANSITIONS = {
  DRAFT: ['VALIDATED', 'CANCELLED'],
  VALIDATED: ['SIMULATED', 'CANCELLED'],
  SIMULATED: ['AWAITING_APPROVAL', 'CANCELLED'],
  AWAITING_APPROVAL: ['ACTIVE', 'CANCELLED'],
  ACTIVE: ['PAUSED', 'COMPLETED', 'FAILED', 'NEEDS_INTERVENTION', 'CANCELLED'],
  PAUSED: ['ACTIVE', 'FAILED', 'CANCELLED'],
  NEEDS_INTERVENTION: ['ACTIVE', 'COMPLETED', 'FAILED', 'CANCELLED'],
  COMPLETED: [],
  FAILED: [],
  CANCELLED: [],
};
export const canTransition = (from, to) => (TRANSITIONS[from] || []).includes(to);

export const GOALS = ['DEPART_BY', 'WINDOW', 'ESTIMATE'];
export const DEFAULT_CHARGING_EFFICIENCY_PCT = 90;
export const NO_DEADLINE_TIMEOUT_MS = 48 * 3600 * 1000;
const HHMM = /^([01]\d|2[0-3]):([0-5]\d)$/;

export const parseHHMM = (s) => {
  const m = HHMM.exec(typeof s === 'string' ? s : '');
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
};

/** Next occurrence (strictly after `now`) of a local HH:MM. */
export function nextLocalTime(minuteOfDay, now, tzOffsetMin) {
  const localNow = now + tzOffsetMin * 60000;
  const dayStart = Math.floor(localNow / 86400000) * 86400000;
  let t = dayStart + minuteOfDay * 60000;
  if (t <= localNow) t += 86400000;
  return t - tzOffsetMin * 60000;
}

const isNum = (v) => typeof v === 'number' && Number.isFinite(v);

/** Validates a vehicle/tariff profile (user-entered). Returns {ok, errors, profile}. */
export function validateProfile(p) {
  const errors = [];
  const out = { vehicle: {}, tariff: null, preferredWindow: null, tzOffsetMin: 0 };
  const v = p?.vehicle ?? {};
  const range = (name, val, lo, hi) => {
    if (val === undefined || val === null) return undefined;
    if (!isNum(val) || val < lo || val > hi) { errors.push(`${name} must be a number between ${lo} and ${hi}`); return undefined; }
    return val;
  };
  out.vehicle.batteryCapacityKwh = range('vehicle.batteryCapacityKwh', v.batteryCapacityKwh, 1, 250);
  out.vehicle.efficiencyKmPerKwh = range('vehicle.efficiencyKmPerKwh', v.efficiencyKmPerKwh, 1, 15);
  out.vehicle.chargingEfficiencyPct = range('vehicle.chargingEfficiencyPct', v.chargingEfficiencyPct, 50, 100);
  out.tzOffsetMin = range('tzOffsetMin', p?.tzOffsetMin, -720, 840) ?? 0;
  const t = p?.tariff;
  if (t) {
    const currency = typeof t.currency === 'string' && /^[A-Z]{3}$/.test(t.currency) ? t.currency : null;
    if (!currency) errors.push('tariff.currency must be a 3-letter code');
    if (t.type === 'FLAT') {
      if (!isNum(t.pricePerKwh) || t.pricePerKwh < 0 || t.pricePerKwh > 100) errors.push('tariff.pricePerKwh invalid');
      else out.tariff = { type: 'FLAT', pricePerKwh: t.pricePerKwh, currency, note: typeof t.note === 'string' ? t.note.slice(0, 200) : null };
    } else if (t.type === 'TOU') {
      const periods = Array.isArray(t.periods) ? t.periods : [];
      const ok = periods.length > 0 && periods.length <= 12 && periods.every((x) =>
        Number.isInteger(x?.startMin) && Number.isInteger(x?.endMin) && x.startMin >= 0 && x.startMin < 1440 &&
        x.endMin >= 0 && x.endMin < 1440 && isNum(x.pricePerKwh) && x.pricePerKwh >= 0 && x.pricePerKwh <= 100);
      if (!ok) errors.push('tariff.periods invalid');
      else out.tariff = { type: 'TOU', periods: periods.map(({ startMin, endMin, pricePerKwh }) => ({ startMin, endMin, pricePerKwh })), currency };
    } else {
      errors.push('tariff.type must be FLAT or TOU');
    }
  }
  const w = p?.preferredWindow;
  if (w) {
    if (Number.isInteger(w.startMin) && Number.isInteger(w.endMin) && w.startMin >= 0 && w.startMin < 1440 &&
      w.endMin >= 0 && w.endMin < 1440 && w.startMin !== w.endMin) out.preferredWindow = { startMin: w.startMin, endMin: w.endMin };
    else errors.push('preferredWindow invalid');
  }
  return { ok: errors.length === 0, errors, profile: out };
}

/**
 * Structural validation of a mission spec (as proposed by the model or the
 * user). Types only — semantics are checked by resolveMission.
 */
export function validateSpec(s) {
  const errors = [];
  if (!s || typeof s !== 'object') return { ok: false, errors: ['spec must be an object'] };
  if (!GOALS.includes(s.goal)) errors.push(`goal must be one of ${GOALS.join(', ')}`);
  const n = (k, lo, hi) => {
    if (s[k] === undefined || s[k] === null) return;
    if (!isNum(s[k]) || s[k] < lo || s[k] > hi) errors.push(`${k} must be between ${lo} and ${hi}`);
  };
  n('targetEnergyKwh', 0.1, 200);
  n('targetSocPct', 1, 100);
  n('currentSocPct', 0, 100);
  n('batteryCapacityKwh', 1, 250);
  n('assumedPowerW', 100, 22000);
  n('efficiencyPct', 50, 100);
  if (s.departureAtMs !== undefined && s.departureAtMs !== null && !Number.isInteger(s.departureAtMs)) errors.push('departureAtMs must be epoch milliseconds');
  if (s.departureAtMs != null && s.departureLocal != null) errors.push('Give departureLocal or departureAtMs, not both.');
  for (const k of ['departureLocal', 'windowStartLocal', 'windowEndLocal']) {
    if (s[k] !== undefined && s[k] !== null && parseHHMM(s[k]) === null) errors.push(`${k} must be HH:MM (24 h)`);
  }
  if (s.note !== undefined && (typeof s.note !== 'string' || s.note.length > 300)) errors.push('note must be a string ≤ 300 chars');
  const allowed = new Set(['goal', 'targetEnergyKwh', 'targetSocPct', 'currentSocPct', 'batteryCapacityKwh', 'assumedPowerW',
    'departureLocal', 'departureAtMs', 'efficiencyPct', 'windowStartLocal', 'windowEndLocal', 'usePreferredWindow', 'note']);
  for (const k of Object.keys(s)) if (!allowed.has(k)) errors.push(`unknown field ${k}`);
  return { ok: errors.length === 0, errors };
}

/**
 * Chooses the power assumption: a power the user explicitly stated wins (it is
 * their scenario), then live measured power while charging, then history.
 */
export function powerAssumption(assessment, spec, history) {
  const m = assessment?.measurements ?? {};
  if (isNum(spec?.assumedPowerW)) return { powerW: spec.assumedPowerW, basis: 'USER', uncertaintyPct: 20 };
  if (assessment?.freshness === 'LIVE' && assessment.state === 'CHARGING' && isNum(m.powerW) && m.powerW > 100) {
    const basis = { REAL: 'MEASURED_REAL', UNVERIFIED: 'MEASURED_UNVERIFIED', SIMULATED: 'MEASURED_SIMULATED' }[assessment.measurementProvenance] ?? 'MEASURED_UNVERIFIED';
    return { powerW: m.powerW, basis, uncertaintyPct: basis === 'MEASURED_REAL' ? 5 : 20 };
  }
  if (history && isNum(history.avgChargingPowerW) && history.avgChargingPowerW > 100) {
    const sim = history.provenance === 'SIMULATED';
    return { powerW: history.avgChargingPowerW, basis: sim ? 'HISTORY_SIMULATED' : 'HISTORY', uncertaintyPct: 25 };
  }
  return null;
}

/**
 * Resolves a spec against the clock, the profile and live data.
 * Never fills a gap with an invented value: missing inputs are listed.
 */
export function resolveMission(spec, { now, profile, assessment, history }) {
  const missing = [];
  const errors = [];
  const assumptions = [];
  const tz = profile?.tzOffsetMin ?? 0;
  const out = { tzOffsetMin: tz };

  // Target energy.
  if (isNum(spec.targetEnergyKwh) && isNum(spec.targetSocPct)) {
    errors.push('Give either a target energy (kWh) or a target battery %, not both.');
  } else if (isNum(spec.targetEnergyKwh)) {
    out.targetWh = spec.targetEnergyKwh * 1000;
    out.targetBasis = 'USER_ENERGY';
  } else if (isNum(spec.targetSocPct)) {
    const cap = spec.batteryCapacityKwh ?? profile?.vehicle?.batteryCapacityKwh;
    if (!isNum(cap)) missing.push('batteryCapacityKwh');
    if (!isNum(spec.currentSocPct)) missing.push('currentSocPct');
    if (isNum(cap) && isNum(spec.currentSocPct)) {
      if (spec.targetSocPct <= spec.currentSocPct) errors.push('Target battery % must be above the current battery %.');
      else {
        const eff = spec.efficiencyPct ?? profile?.vehicle?.chargingEfficiencyPct ?? DEFAULT_CHARGING_EFFICIENCY_PCT;
        if (spec.efficiencyPct === undefined && profile?.vehicle?.chargingEfficiencyPct === undefined) assumptions.push(`Charging efficiency assumed ${eff} % (not configured).`);
        out.targetWh = (cap * 1000 * (spec.targetSocPct - spec.currentSocPct)) / 100 / (eff / 100);
        out.targetBasis = 'USER_SOC_ESTIMATE';
        assumptions.push(`Battery % values are user-entered estimates; the wallbox cannot read the vehicle battery.`);
      }
    }
  } else {
    missing.push('targetEnergyKwh or targetSocPct');
  }

  // Deadline.
  if (spec.departureLocal) {
    out.deadlineMs = nextLocalTime(parseHHMM(spec.departureLocal), now, tz);
  } else if (Number.isInteger(spec.departureAtMs)) {
    if (spec.departureAtMs <= now) errors.push('The departure time has already passed.');
    else if (spec.departureAtMs - now > 48 * 3600 * 1000) errors.push('Departure is more than 48 h ahead (beyond the simulation horizon).');
    else out.deadlineMs = spec.departureAtMs;
  } else if (spec.goal === 'DEPART_BY') {
    missing.push('departureLocal');
  }

  // Window.
  if (spec.windowStartLocal || spec.windowEndLocal) {
    const a = parseHHMM(spec.windowStartLocal);
    const b = parseHHMM(spec.windowEndLocal);
    if (a === null || b === null) missing.push(a === null ? 'windowStartLocal' : 'windowEndLocal');
    else if (a === b) errors.push('Charging window start and end are the same.');
    else out.window = { startMin: a, endMin: b };
  } else if (spec.usePreferredWindow || spec.goal === 'WINDOW') {
    if (profile?.preferredWindow) out.window = profile.preferredWindow;
    else missing.push('charging window (windowStartLocal/windowEndLocal or a preferred window in the profile)');
  }

  // Power.
  const p = powerAssumption(assessment, spec, history);
  if (!p) missing.push('assumedPowerW (no live charging power or charging history to estimate from)');
  else Object.assign(out, { powerW: p.powerW, powerBasis: p.basis, uncertaintyPct: p.uncertaintyPct });

  out.tariff = profile?.tariff ?? null;
  out.voltageV = assessment?.measurements?.voltageV ?? null;
  out.chargerLimitA = assessment?.config?.currentLimitA ?? null;
  const lm = assessment?.loadManagement;
  out.house = lm?.realDataAvailable && isNum(lm.houseLimitA) ? { limitA: lm.houseLimitA, loadA: lm.houseCurrentA } : null;

  return { ok: missing.length === 0 && errors.length === 0, missing, errors, assumptions, resolved: out };
}

/** Simulation of a resolved mission (all applicable strategies). */
export function planMission(spec, resolved, now) {
  const base = {
    startMs: now, tzOffsetMin: resolved.tzOffsetMin, powerW: resolved.powerW, powerBasis: resolved.powerBasis,
    targetWh: resolved.targetWh, deadlineMs: resolved.deadlineMs ?? null, window: resolved.window ?? null,
    tariff: resolved.tariff, voltageV: resolved.voltageV, chargerLimitA: resolved.chargerLimitA,
    house: resolved.house, uncertaintyPct: resolved.uncertaintyPct,
  };
  const strategies = spec.goal === 'WINDOW' ? ['WINDOW'] : ['NOW', ...(base.window ? ['WINDOW'] : []), 'CHEAPEST'];
  const cmp = compareStrategies(base, strategies);
  // Strategies that do not apply (no TOU tariff…) are reported, not hidden.
  return cmp;
}

/**
 * Monitoring step for an ACTIVE mission. Returns {status?, reason?, progress}
 * — status only when a transition is needed. Idempotent for the same frame.
 */
export function evaluateMission(m, a, now) {
  if (m.status !== 'ACTIVE') return null;
  const target = m.resolved?.targetWh ?? null;
  const deadline = m.resolved?.deadlineMs ?? null;
  const prog = { deliveredWh: 0, lastSessionId: null, lastSessionWh: 0, ...(m.progress || {}) };
  const notes = [];

  // Energy accounting across sessions.
  if (a?.usable && a.session?.id && isNum(a.session.energyWh)) {
    if (a.session.id === prog.lastSessionId) prog.deliveredWh += Math.max(0, a.session.energyWh - prog.lastSessionWh);
    else prog.deliveredWh += Math.max(0, a.session.energyWh);
    prog.lastSessionId = a.session.id;
    prog.lastSessionWh = a.session.energyWh;
  }
  prog.deliveredWh = Math.round(prog.deliveredWh * 10) / 10;
  prog.lastEvalMs = now;
  prog.dataProvenance = a?.measurementProvenance ?? 'UNKNOWN';
  if (prog.dataProvenance === 'SIMULATED') notes.push('Progress is based on SIMULATED meter data.');

  const done = target !== null && prog.deliveredWh >= target;
  if (done) return { status: 'COMPLETED', reason: 'TARGET_REACHED', progress: { ...prog, notes } };
  if (deadline !== null && now > deadline) return { status: 'FAILED', reason: 'DEADLINE_MISSED', progress: { ...prog, notes } };
  if (deadline === null && now - (m.activatedAtMs ?? now) > NO_DEADLINE_TIMEOUT_MS) {
    return { status: 'FAILED', reason: 'MISSION_TIMEOUT', progress: { ...prog, notes } };
  }
  if (!a || a.freshness === 'OFFLINE' || (a.ageMs !== null && a.ageMs > STALE_LIMIT_MS)) {
    return { status: 'NEEDS_INTERVENTION', reason: 'TELEMETRY_STALE', progress: { ...prog, notes } };
  }
  if (a.faults.length) {
    return { status: 'NEEDS_INTERVENTION', reason: `FAULT:${a.faults.join(',')}`, progress: { ...prog, notes } };
  }
  if (a.gridAvailable === false) {
    return { status: 'NEEDS_INTERVENTION', reason: 'GRID_UNAVAILABLE', progress: { ...prog, notes } };
  }
  // At risk: at the current (or planned) power the rest will not fit before the deadline.
  const pw = a.state === 'CHARGING' && isNum(a.measurements.powerW) && a.measurements.powerW > 100 ? a.measurements.powerW : m.resolved?.powerW;
  prog.atRisk = false;
  if (deadline !== null && target !== null && isNum(pw) && pw > 0) {
    const needMs = ((target - prog.deliveredWh) / pw) * 3600000;
    prog.atRisk = needMs > deadline - now;
    if (prog.atRisk) notes.push('At the current power the target will not be reached before the deadline.');
  }
  return { progress: { ...prog, notes } };
}
