// Regenerates test/twin_vectors.json from the authoritative JS twin.
// Both the JS and the Dart (smartcharge/test/twin_engine_test.dart) suites
// assert these vectors, so the app's What-If Lab cannot drift from the backend.
//   node scripts/gen_twin_vectors.mjs
import { writeFileSync } from 'node:fs';
import { compareStrategies } from '../lib/twin.js';

const H = 3600000;
const T0 = Date.UTC(2026, 9, 24, 20, 0, 0);
const base = { startMs: T0, tzOffsetMin: 180, powerW: 2000, powerBasis: 'USER', targetWh: 10000, deadlineMs: T0 + 10 * H,
  window: null, tariff: null, voltageV: 230, chargerLimitA: 16, house: null, uncertaintyPct: 0, stepMin: 5 };
const tou = { type: 'TOU', currency: 'EGP', periods: [{ startMin: 0, endMin: 360, pricePerKwh: 0.5 }, { startMin: 360, endMin: 0, pricePerKwh: 2 }] };
const flat = { type: 'FLAT', pricePerKwh: 1.15, currency: 'EGP' };
const cases = {
  now_basic: base,
  flat_tariff_with_window: { ...base, tariff: flat, window: { startMin: 60, endMin: 360 } },
  tou_cheapest: { ...base, tariff: tou },
  deadline_too_early: { ...base, deadlineMs: T0 + 2 * H },
  uncertainty_band: { ...base, uncertaintyPct: 20, deadlineMs: T0 + 5.5 * H },
  overcurrent: { ...base, powerW: 5000 },
  house_blocked: { ...base, house: { limitA: 20, loadA: 15 } },
  odd_power_partial_slots: { ...base, powerW: 3333, targetWh: 7777, tariff: flat, uncertaintyPct: 10, deadlineMs: null },
  window_across_midnight_no_deadline: { ...base, deadlineMs: null, window: { startMin: 1380, endMin: 300 }, targetWh: 15000 },
  measured_simulated: { ...base, powerW: 2300, powerBasis: 'MEASURED_SIMULATED', chargerLimitA: 16.5 },
};
const out = {};
for (const [name, input] of Object.entries(cases)) out[name] = { input, expected: compareStrategies(input) };
writeFileSync(new URL('../test/twin_vectors.json', import.meta.url), JSON.stringify(out, null, 1) + '\n');
console.log(`wrote ${Object.keys(out).length} vectors`);
