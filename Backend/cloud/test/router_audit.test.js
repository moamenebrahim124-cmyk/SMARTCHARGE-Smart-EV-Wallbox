// Final delivery audit (2026-11-17): every app route needs a valid app token,
// device routes need the device key, oversized / non-object bodies are refused.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createApi } from '../lib/core.js';
import { createMissionControl } from '../lib/mission_control.js';
import { createHandler, MAX_BODY_BYTES } from '../lib/router.js';

function handler() {
  const db = newDb();
  db.public.none(readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'));
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (t, p) => (await pool.query(t, p)).rows;
  const env = { REGISTRATION_KEY: 'reg-key-for-tests-0123456789' };
  const api = createApi({ query, env, log: () => {} });
  const mc = createMissionControl({ query, env, authApp: api.authApp });
  return createHandler(api, mc.handlers);
}

const call = async (h, method, path, { body, raw, headers = {} } = {}) => {
  const res = await h(new Request(`https://fn.example${path}`, {
    method, headers: { 'content-type': 'application/json', ...headers },
    body: raw ?? (body ? JSON.stringify(body) : undefined),
  }));
  return { status: res.status, body: await res.json() };
};

const APP_ROUTES = [
  ['GET', '/api/app/state'], ['POST', '/api/app/command'], ['GET', '/api/app/command?id=x'],
  ['GET', '/api/app/mc/overview'], ['GET', '/api/app/profile'], ['POST', '/api/app/profile'],
  ['POST', '/api/app/agent'], ['GET', '/api/app/missions'], ['POST', '/api/app/missions'],
  ['POST', '/api/app/missions/transition'], ['POST', '/api/app/simulate'], ['GET', '/api/app/diagnosis'],
  ['GET', '/api/app/actions'], ['POST', '/api/app/actions/decide'], ['GET', '/api/app/audit'],
  ['POST', '/api/app/planner'], ['POST', '/api/app/planner/approve'], ['POST', '/api/app/assistant'],
  ['POST', '/api/app/forecast'], ['POST', '/api/app/bill'],
];

test('every app route refuses a missing or forged token (401), never 200/500', async () => {
  const h = handler();
  for (const [m, p] of APP_ROUTES) {
    const none = await call(h, m, p, { body: m === 'POST' ? {} : undefined });
    assert.equal(none.status, 401, `${m} ${p} without token`);
    const forged = await call(h, m, p, { body: m === 'POST' ? {} : undefined, headers: { authorization: 'Bearer ' + 'f'.repeat(64) } });
    assert.equal(forged.status, 401, `${m} ${p} with a forged token`);
  }
});

test('device routes refuse missing credentials', async () => {
  const h = handler();
  assert.equal((await call(h, 'POST', '/api/device/register', { body: { deviceId: 'WB-X' } })).status, 401);
  assert.equal((await call(h, 'POST', '/api/device/sync', { body: {} })).status, 401);
  assert.equal((await call(h, 'POST', '/api/device/pair-code', { body: {} })).status, 401);
});

test('oversized bodies → 413; non-object JSON → 400; health stays public', async () => {
  const h = handler();
  const big = JSON.stringify({ pad: 'x'.repeat(MAX_BODY_BYTES) });
  assert.equal((await call(h, 'POST', '/api/app/pair', { raw: big })).status, 413);
  assert.equal((await call(h, 'POST', '/api/app/pair', { raw: '[1,2]' })).status, 400);
  assert.equal((await call(h, 'POST', '/api/app/pair', { raw: '"x"' })).status, 400);
  assert.equal((await call(h, 'POST', '/api/app/pair', { raw: '{bad' })).status, 400);
  assert.equal((await call(h, 'GET', '/api/health')).status, 200);
  assert.equal((await call(h, 'GET', '/api/nope')).status, 404);
});
