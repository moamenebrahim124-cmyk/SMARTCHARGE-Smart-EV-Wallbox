// Digital Twin — deterministic charging simulation. It never touches the
// wallbox; every result is labelled SIMULATED.
//
// Model (documented, deliberately simple):
// * Time is divided into fixed slots (default 5 min) from `startMs` up to the
//   deadline (or a 48 h horizon without one).
// * The vehicle draws a constant power P while charging. This wallbox has no
//   control pilot: it can switch the outlet on/off but cannot set the current.
//   So a strategy chooses WHICH slots to charge in, never the power level.
// * House headroom (only when a real CT measured the house current): if the
//   vehicle's current exceeds (house limit − house load) the load manager would
//   keep charging paused → that slot delivers nothing. House load is assumed
//   constant at the measured value (stated as an assumption).
// * If the vehicle current exceeds the wallbox current limit, the plan is
//   flagged: the ESP32 would trip (OVERCURRENT), so the plan is not executable.
// * Uncertainty: the power is varied by ±uncertainty to give an earliest /
//   latest completion band.
//
// Strategies:
// * NOW      — charge in every slot from the start until the target is met.
// * WINDOW   — charge only in slots inside the preferred local time window.
// * CHEAPEST — only with a time-of-use tariff and a deadline: objective is the
//   minimum energy cost subject to delivering the target before the deadline;
//   solved exactly for constant power by taking the cheapest slots (ties →
//   earliest). Without TOU prices it is not offered (no invented savings).

export const DEFAULT_STEP_MIN = 5;
export const HORIZON_MS = 48 * 3600 * 1000;
export const STRATEGIES = ['NOW', 'WINDOW', 'CHEAPEST'];

const MIN = 60000;
const round = (v, d = 0) => (v === null || v === undefined ? null : Math.round(v * 10 ** d) / 10 ** d);

/** Local minute of day (0…1439) of an epoch ms for a UTC offset in minutes. */
export function localMinuteOfDay(ms, tzOffsetMin) {
  const m = Math.floor((ms + tzOffsetMin * MIN) / MIN) % 1440;
  return (m + 1440) % 1440;
}

/** Is a local minute inside [start, end)? Handles windows across midnight. */
export function inWindow(minute, w) {
  if (!w) return true;
  if (w.startMin === w.endMin) return true;
  return w.startMin < w.endMin ? minute >= w.startMin && minute < w.endMin : minute >= w.startMin || minute < w.endMin;
}

/** Price per kWh for a local minute, or null when no tariff is configured. */
export function priceAt(tariff, minute) {
  if (!tariff) return null;
  if (tariff.type === 'FLAT') return tariff.pricePerKwh;
  if (tariff.type === 'TOU') {
    const p = tariff.periods.find((x) => inWindow(minute, x));
    return p ? p.pricePerKwh : null;
  }
  return null;
}

/**
 * @param {object} i
 * @param {number} i.startMs
 * @param {number} i.tzOffsetMin
 * @param {number} i.powerW              assumed constant vehicle power
 * @param {string} i.powerBasis          where powerW comes from (MEASURED_REAL | MEASURED_UNVERIFIED | MEASURED_SIMULATED | USER)
 * @param {number} i.targetWh            energy to deliver at the wall
 * @param {number|null} [i.deadlineMs]
 * @param {'NOW'|'WINDOW'|'CHEAPEST'} i.strategy
 * @param {{startMin:number,endMin:number}|null} [i.window]
 * @param {object|null} [i.tariff]       {type:'FLAT', pricePerKwh, currency} | {type:'TOU', periods:[{startMin,endMin,pricePerKwh}], currency}
 * @param {number|null} [i.voltageV]
 * @param {number|null} [i.chargerLimitA]
 * @param {{limitA:number, loadA:number}|null} [i.house]  only from a real CT
 * @param {number} [i.uncertaintyPct]
 * @param {number} [i.stepMin]
 */
export function simulatePlan(i) {
  const stepMin = i.stepMin ?? DEFAULT_STEP_MIN;
  const stepMs = stepMin * MIN;
  const assumptions = [];
  const warnings = [];
  const violations = [];
  const end = i.deadlineMs ?? i.startMs + HORIZON_MS;
  const result = (extra) => ({
    label: 'SIMULATED',
    strategy: i.strategy,
    method: `Deterministic slot simulation (${stepMin}-min slots), constant vehicle power, on/off switching only.`,
    inputs: {
      powerW: i.powerW, powerBasis: i.powerBasis, targetWh: i.targetWh, deadlineMs: i.deadlineMs ?? null,
      window: i.window ?? null, tariffType: i.tariff?.type ?? null, uncertaintyPct: i.uncertaintyPct ?? 0,
    },
    assumptions,
    warnings,
    violations,
    ...extra,
  });

  if (!(i.powerW > 0)) return result({ feasible: false, reason: 'NO_POWER_ESTIMATE', segments: [] });
  if (!(i.targetWh > 0)) return result({ feasible: false, reason: 'NO_TARGET', segments: [] });
  if (end <= i.startMs) return result({ feasible: false, reason: 'DEADLINE_IN_PAST', segments: [] });

  assumptions.push(`Vehicle draws a constant ${round(i.powerW)} W while charging (${i.powerBasis}).`);
  if (i.powerBasis === 'MEASURED_SIMULATED') warnings.push('Power comes from a SIMULATED meter, not a real measurement.');
  if (i.powerBasis === 'MEASURED_UNVERIFIED') warnings.push('Current channel is not calibrated against a reference (UNVERIFIED).');
  assumptions.push('Energy is measured at the wallbox (AC side); battery-side energy is lower by the charging losses.');

  const voltage = i.voltageV ?? null;
  const vehicleA = voltage ? i.powerW / voltage : null;
  if (i.chargerLimitA && vehicleA !== null && vehicleA > i.chargerLimitA) {
    violations.push(`Vehicle current ${round(vehicleA, 1)} A exceeds the wallbox limit ${i.chargerLimitA} A — the ESP32 would trip (OVERCURRENT).`);
  }
  let houseBlocked = false;
  if (i.house) {
    if (vehicleA === null) {
      warnings.push('House headroom not evaluated: no voltage measurement to convert power to current.');
    } else {
      const headroom = i.house.limitA - i.house.loadA;
      assumptions.push(`House load stays at the measured ${round(i.house.loadA, 1)} A (limit ${i.house.limitA} A).`);
      if (vehicleA > headroom) {
        houseBlocked = true;
        violations.push(`Vehicle current ${round(vehicleA, 1)} A exceeds house headroom ${round(headroom, 1)} A — the load manager would keep charging paused.`);
      }
    }
  } else {
    assumptions.push('House load not modelled (no real house CT data).');
  }

  if (i.strategy === 'CHEAPEST' && (i.tariff?.type !== 'TOU' || !i.deadlineMs)) {
    return result({
      feasible: false,
      reason: i.tariff?.type !== 'TOU' ? 'NO_TIME_OF_USE_TARIFF' : 'NO_DEADLINE',
      segments: [],
    });
  }
  if (i.strategy === 'WINDOW' && !i.window) return result({ feasible: false, reason: 'NO_WINDOW', segments: [] });

  // Build slots.
  const slots = [];
  for (let t = i.startMs; t < end; t += stepMs) {
    const minute = localMinuteOfDay(t, i.tzOffsetMin);
    slots.push({ t, durMs: Math.min(stepMs, end - t), minute, price: priceAt(i.tariff, minute) });
  }
  const eligible = slots.filter((s) => (i.strategy === 'WINDOW' ? inWindow(s.minute, i.window) : true));
  const ordered = i.strategy === 'CHEAPEST'
    ? [...eligible].sort((a, b) => (a.price ?? Infinity) - (b.price ?? Infinity) || a.t - b.t)
    : eligible;

  const run = (powerW) => {
    let remaining = i.targetWh;
    const used = [];
    if (!houseBlocked) {
      for (const s of ordered) {
        if (remaining <= 0) break;
        const cap = (powerW * s.durMs) / 3600000;
        const e = Math.min(cap, remaining);
        used.push({ ...s, energyWh: e, usedMs: (e / powerW) * 3600000 });
        remaining -= e;
      }
    }
    used.sort((a, b) => a.t - b.t);
    const deliveredWh = i.targetWh - Math.max(0, remaining);
    const completionMs = remaining <= 1e-9 && used.length ? Math.max(...used.map((u) => u.t + u.usedMs)) : null;
    return { used, deliveredWh, completionMs };
  };

  const base = run(i.powerW);
  const u = Math.max(0, i.uncertaintyPct ?? 0) / 100;
  const low = u > 0 ? run(i.powerW * (1 - u)) : base;
  const high = u > 0 ? run(i.powerW * (1 + u)) : base;

  // Merge consecutive used slots into segments.
  const segments = [];
  for (const s of base.used) {
    const last = segments[segments.length - 1];
    if (last && last.endMs === s.t && last.pricePerKwh === s.price) {
      last.endMs = s.t + s.usedMs;
      last.energyWh += s.energyWh;
    } else {
      segments.push({ startMs: s.t, endMs: s.t + s.usedMs, energyWh: s.energyWh, pricePerKwh: s.price });
    }
  }
  let cost = null;
  if (i.tariff && base.used.every((s) => s.price !== null)) {
    cost = base.used.reduce((sum, s) => sum + (s.energyWh / 1000) * s.price, 0);
  } else if (i.tariff) {
    warnings.push('Tariff does not cover every charging slot — cost not estimated.');
  }
  if (!i.tariff) assumptions.push('No tariff configured — cost not estimated.');
  const feasible = base.completionMs !== null && violations.length === 0;
  const chargingMs = base.used.reduce((s, x) => s + x.usedMs, 0);

  return result({
    feasible,
    reason: feasible ? null : violations.length ? 'CONSTRAINT_VIOLATION' : 'TARGET_NOT_REACHED_BEFORE_DEADLINE',
    deliveredWh: round(base.deliveredWh, 1),
    shortfallWh: round(i.targetWh - base.deliveredWh, 1),
    startMs: base.used[0]?.t ?? null,
    completionMs: base.completionMs,
    completionBand: {
      earliestMs: high.completionMs,
      latestMs: low.completionMs, // null → the low-power case misses the target
      worstCaseFeasible: low.completionMs !== null && violations.length === 0,
    },
    chargingMinutes: round(chargingMs / MIN, 1),
    estimatedCost: cost === null ? null : round(cost, 2),
    currency: i.tariff?.currency ?? null,
    segments: segments.map((s) => ({ ...s, energyWh: round(s.energyWh, 1) })),
  });
}

/** Runs every applicable strategy on the same inputs. */
export function compareStrategies(input, strategies = STRATEGIES) {
  const results = strategies.map((strategy) => simulatePlan({ ...input, strategy }));
  const feasible = results.filter((r) => r.feasible);
  const notes = [];
  // "Recommended" is only stated against an explicit objective.
  let recommended = null;
  if (feasible.length) {
    const priced = feasible.filter((r) => r.estimatedCost !== null);
    if (priced.length === feasible.length && input.tariff?.type === 'TOU') {
      recommended = priced.reduce((a, b) => (b.estimatedCost < a.estimatedCost ? b : a)).strategy;
      notes.push('Recommendation objective: lowest estimated energy cost among plans that meet the target before the deadline.');
    } else {
      recommended = feasible.reduce((a, b) => (b.completionMs < a.completionMs ? b : a)).strategy;
      notes.push('Recommendation objective: earliest completion (no time-of-use prices, so cost is not optimised).');
    }
  }
  return { label: 'SIMULATED', results, recommended, notes };
}
