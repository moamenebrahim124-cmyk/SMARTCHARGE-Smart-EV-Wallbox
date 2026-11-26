// Run 7: Egyptian tariff / July 2026 bill, ≈ labels, remote STOP always queued.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createApi } from '../lib/core.js';
import { forecastHandler } from '../lib/forecast.js';
import { createMissionControl } from '../lib/mission_control.js';
import { createHandler } from '../lib/router.js';
import { billHandler, energyCharge, monthlyBill, CURRENT_APPROX, PRE_AUG_2026 } from '../lib/tariff.js';
import { T0, frame } from './fixtures.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'd'.repeat(64);
const DEV = `Device WB-001:${SECRET}`;

test('tariff: July 2026 bill (352 kWh, postpaid) reproduces 462.0 EGP with the pre-August table', () => {
  const b = monthlyBill('2026-07', 352);
  assert.equal(b.table, 'PRE_AUG_2026');
  assert.equal(b.energyEgp, 426.4);
  assert.equal(b.fixedEgp, 35.6);
  assert.equal(b.totalEgp, 462.0);
});

test('tariff: segmented rule for both tables', () => {
  const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-9, `${a} vs ${b}`);
  near(energyCharge(100, PRE_AUG_2026), 50 * 0.68 + 50 * 0.78);
  near(energyCharge(650, PRE_AUG_2026), 200 * 0.95 + 150 * 1.55 + 300 * 1.95);
  near(energyCharge(700, PRE_AUG_2026), 700 * 2.10);
  near(energyCharge(352, CURRENT_APPROX), 200 * 1.00 + 150 * 1.73 + 2 * 2.18);
  near(energyCharge(651, CURRENT_APPROX), 651 * 2.35);
  near(energyCharge(1001, CURRENT_APPROX), 1001 * 2.89);
  assert.equal(monthlyBill('2026-08', 300).table, 'CURRENT_APPROX');
  assert.deepEqual(monthlyBill('2026-09', 300).labels, ['≈ Approx.']);
  assert.equal(monthlyBill('2026-09', 0).totalEgp, 0);
});

test('bill handler: malformed input rejected', () => {
  assert.equal(billHandler({ month: '2026-13', kwh: 1 }).body.reason, 'BAD_MONTH');
  assert.equal(billHandler({ month: '2026-07', kwh: -1 }).body.reason, 'BAD_KWH');
  assert.equal(billHandler({ month: '2026-07', kwh: '352' }).body.reason, 'BAD_KWH');
  assert.equal(billHandler({ month: '2026-07', kwh: 352, fixedEgp: -5 }).body.reason, 'BAD_FIXED');
  assert.equal(billHandler({ month: '2026-07', kwh: 352 }).body.bill.totalEgp, 462.0);
});

test('forecast: ≈ month-end bill block with the tariff valid in that month', () => {
  const f = forecastHandler({ year: 2026, month: 10, mtdKwh: 120, daysElapsed: 12 }).body.forecast;
  assert.equal(f.labels[0], '≈ Approx.');
  assert.equal(f.bill.table, 'CURRENT_APPROX');
  assert.equal(f.bill.approx, true);
  assert.ok(f.bill.totalEgp > 35.6);
});

async function setup() {
  const db = newDb();
  db.public.none(SCHEMA);
  db.public.none(MIGRATION);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (text, params) => (await pool.query(text, params)).rows;
  let t = T0;
  const now = () => t;
  const env = { REGISTRATION_KEY: REG };
  let mc = null;
  const api = createApi({ query, now, env, onDeviceSync: (id, tel, at) => mc.service.onDeviceSync(id, tel, at) });
  mc = createMissionControl({ query, now, env, authApp: api.authApp });
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(DEV, { code: '87654321' });
  const bearer = `Bearer ${(await api.appPair('1.2.3.4', { code: '87654321' })).body.token}`;
  await api.deviceSync(DEV, { telemetry: frame() });
  return { api, mc, query, bearer, advance: (ms) => { t += ms; } };
}

test('bill endpoint over HTTP: app token required, July bill = 462.0, writes nothing', async () => {
  const { api, mc, query, bearer } = await setup();
  const handler = createHandler(api, mc.handlers);
  const post = (auth, body) => handler(new Request('https://x/api/app/bill', {
    method: 'POST', headers: { ...(auth ? { authorization: auth } : {}), 'content-type': 'application/json' }, body: JSON.stringify(body),
  }));
  const before = (await query('SELECT count(*)::int AS n FROM commands', []))[0].n;
  assert.equal((await post(null, { month: '2026-07', kwh: 352 })).status, 401);
  const res = await post(bearer, { month: '2026-07', kwh: 352 });
  assert.equal(res.status, 200);
  assert.equal((await res.json()).bill.totalEgp, 462.0);
  assert.equal((await post(bearer, { month: 'x', kwh: 352 })).status, 400);
  assert.equal((await query('SELECT count(*)::int AS n FROM commands', []))[0].n, before);
});

test('remote STOP is queued for the device even while it is offline (the box accepts STOP in every link state)', async () => {
  const { api, bearer, advance } = await setup();
  advance(10 * 60 * 1000); // device silent for 10 min → offline in /api/app/state
  const st = await api.appState(bearer);
  assert.equal(st.body.device.online, false);
  const r = await api.appCommand(bearer, { id: 'run7-stop-0001', cmd: 'STOP_CHARGING', origin: 'REAL' });
  assert.equal(r.status, 200);
  assert.equal(r.body.status, 'pending');
  const sim = await api.appCommand(bearer, { id: 'run7-stop-0002', cmd: 'STOP_CHARGING', origin: 'SIM' });
  assert.equal(sim.status, 403);
});
