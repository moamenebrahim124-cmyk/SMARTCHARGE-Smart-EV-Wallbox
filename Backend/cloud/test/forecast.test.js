// Run 3 monthly consumption forecast (backend). Golden vectors come from the
// Python training script (edge_ai/training/train_forecast.py), so the JS port
// must reproduce the trained model exactly.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createApi } from '../lib/core.js';
import { forecastHandler, predictMonthEnd } from '../lib/forecast.js';
import { FORECAST_MODEL } from '../lib/forecast_model.js';
import { createMissionControl } from '../lib/mission_control.js';
import { createHandler } from '../lib/router.js';
import { T0, frame } from './fixtures.js';

const VECTORS = JSON.parse(readFileSync(new URL('./forecast_vectors.json', import.meta.url), 'utf8'));
const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'c'.repeat(64);
const DEV = `Device WB-001:${SECRET}`;

test('forecast: JS port reproduces every Python golden vector', () => {
  assert.ok(VECTORS.length >= 20);
  for (const v of VECTORS) {
    const got = predictMonthEnd(v.daily, v.year, v.month);
    for (const k of ['mtd_kwh', 'predicted_kwh', 'low_kwh', 'high_kwh']) {
      assert.ok(Math.abs(got[k] - v.expected[k]) < 1e-6 * Math.max(1, Math.abs(v.expected[k])), `${v.year}-${v.month} k=${v.daily.length} ${k}`);
    }
    assert.equal(got.days_in_month, v.expected.days_in_month);
  }
});

test('forecast: labels ≈ Approx. + TRAINED ON PUBLIC DATA (UCI), never presented as a measurement', () => {
  const r = forecastHandler({ year: 2026, month: 10, mtdKwh: 120, daysElapsed: 12, source: 'REAL' });
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.forecast.labels, ['≈ Approx.', 'TRAINED ON PUBLIC DATA (UCI)']); // Run 7 label (was ESTIMATE)
  assert.equal(r.body.forecast.inputSource, 'REAL');
  assert.equal(r.body.forecast.model, FORECAST_MODEL.version);
  assert.ok(r.body.forecast.predicted_kwh > 120 && r.body.forecast.low_kwh >= 120);
  assert.ok(r.body.forecast.low_kwh <= r.body.forecast.predicted_kwh && r.body.forecast.predicted_kwh <= r.body.forecast.high_kwh);
});

test('forecast: scale-free — 10x the consumption gives 10x the forecast (own data needs no code change)', () => {
  const a = predictMonthEnd([8, 9, 7, 10, 8], 2026, 3).predicted_kwh;
  const b = predictMonthEnd([80, 90, 70, 100, 80], 2026, 3).predicted_kwh;
  assert.ok(Math.abs(b - 10 * a) < 1e-9 * b);
});

test('forecast: input validation', () => {
  assert.equal(forecastHandler({ year: 2026, month: 13, mtdKwh: 1, daysElapsed: 1 }).body.reason, 'BAD_DATE');
  assert.equal(forecastHandler({ year: 2026, month: 2, dailyKwh: [1, -2] }).body.reason, 'BAD_DAILY_KWH');
  assert.equal(forecastHandler({ year: 2026, month: 2, dailyKwh: [1, 'x'] }).body.reason, 'BAD_DAILY_KWH');
  assert.equal(forecastHandler({ year: 2026, month: 2, dailyKwh: [] }).body.reason, 'BAD_DAYS_ELAPSED');
  assert.equal(forecastHandler({ year: 2026, month: 2, dailyKwh: Array(28).fill(5) }).body.reason, 'BAD_DAYS_ELAPSED');
  assert.equal(forecastHandler({ year: 2026, month: 2, mtdKwh: NaN, daysElapsed: 3 }).body.reason, 'BAD_MTD');
  assert.equal(forecastHandler({ year: 2026, month: 2, mtdKwh: 50, daysElapsed: 3, source: 'HACK' }).body.forecast.inputSource, 'MANUAL');
});

test('forecast endpoint: app token required, no device/command side effects', async () => {
  const db = newDb();
  db.public.none(SCHEMA);
  db.public.none(MIGRATION);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (text, params) => (await pool.query(text, params)).rows;
  const now = () => T0;
  const env = { REGISTRATION_KEY: REG };
  let mc = null;
  const api = createApi({ query, now, env, onDeviceSync: (id, tel, at) => mc.service.onDeviceSync(id, tel, at) });
  mc = createMissionControl({ query, now, env, authApp: api.authApp });
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(DEV, { code: '12345678' });
  const bearer = `Bearer ${(await api.appPair('1.2.3.4', { code: '12345678' })).body.token}`;
  await api.deviceSync(DEV, { telemetry: frame() });
  const commands = async () => (await query('SELECT count(*)::int AS n FROM commands', []))[0].n;
  const before = await commands();

  assert.equal((await mc.handlers.forecast('Bearer nope', { year: 2026, month: 10, mtdKwh: 10, daysElapsed: 2 })).status, 401);
  const r = await mc.handlers.forecast(bearer, { year: 2026, month: 10, dailyKwh: [6, 7, 5] });
  assert.equal(r.status, 200);
  assert.ok(r.body.forecast.predicted_kwh > 18);
  assert.equal(await commands(), before);

  const handler = createHandler(api, mc.handlers);
  const res = await handler(new Request('https://x/api/app/forecast', {
    method: 'POST', headers: { authorization: bearer, 'content-type': 'application/json' },
    body: JSON.stringify({ year: 2026, month: 10, mtdKwh: 30, daysElapsed: 5 }),
  }));
  assert.equal(res.status, 200);
  assert.equal((await res.json()).forecast.labels[0], '≈ Approx.');
});
