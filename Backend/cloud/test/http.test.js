// HTTP-level tests: router (Request → Response) end to end on pg-mem, and the
// Neon HTTP SQL client's wire format / type conversion with a fake endpoint.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createApi } from '../lib/core.js';
import { neonHttp } from '../lib/neonhttp.js';
import { createHandler } from '../lib/router.js';

const REG = 'reg-key-for-tests-0123456789';
const SECRET = 'c'.repeat(64);

function handler() {
  const db = newDb();
  db.public.none(readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'));
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  return createHandler(createApi({ query: async (t, p) => (await pool.query(t, p)).rows, env: { REGISTRATION_KEY: REG } }));
}

const call = async (h, method, path, { body, headers = {} } = {}) => {
  const res = await h(new Request(`https://fn.example${path}`, {
    method, headers: { 'content-type': 'application/json', ...headers }, body: body ? JSON.stringify(body) : undefined,
  }));
  return { status: res.status, body: await res.json(), headers: res.headers };
};

test('full flow over HTTP: register → pair → app command → device sync/ack → app sees result', async () => {
  const h = handler();
  assert.equal((await call(h, 'GET', '/api/health')).body.ok, true);
  assert.equal((await call(h, 'POST', '/api/device/register', { body: { deviceId: 'WB-001', secret: SECRET } })).status, 401);
  const reg = await call(h, 'POST', '/api/device/register', { body: { deviceId: 'WB-001', secret: SECRET }, headers: { 'x-registration-key': REG } });
  assert.equal(reg.status, 200);
  const dev = { authorization: `Device WB-001:${SECRET}` };
  assert.equal((await call(h, 'POST', '/api/device/pair-code', { body: { code: '24681357' }, headers: dev })).status, 200);
  const pair = await call(h, 'POST', '/api/app/pair', { body: { code: '2468-1357' } });
  assert.equal(pair.status, 200);
  const app = { authorization: `Bearer ${pair.body.token}` };

  await call(h, 'POST', '/api/device/sync', { body: { telemetry: { device: { id: 'WB-001' }, charging: { state: 'READY', authId: 'a1b2c3d4' } } }, headers: dev });
  const st = await call(h, 'GET', '/api/app/state', { headers: app });
  assert.equal(st.body.device.online, true);
  assert.equal(st.body.telemetry.charging.authId, 'a1b2c3d4');
  assert.equal(st.headers.get('cache-control'), 'no-store');

  assert.equal((await call(h, 'POST', '/api/app/command', { body: { id: 'app-xyz-1-abcd', cmd: 'START_CHARGING', args: { authId: 'a1b2c3d4' } }, headers: app })).status, 200);
  const sync = await call(h, 'POST', '/api/device/sync', { body: {}, headers: dev });
  assert.equal(sync.body.commands[0].cmd, 'START_CHARGING');
  await call(h, 'POST', '/api/device/sync', { body: { acks: [{ id: 'app-xyz-1-abcd', ok: true }] }, headers: dev });
  const res = await call(h, 'GET', '/api/app/command?id=app-xyz-1-abcd', { headers: app });
  assert.equal(res.body.status, 'ok');

  assert.equal((await call(h, 'GET', '/api/app/state')).status, 401, 'no token → 401');
  assert.equal((await call(h, 'GET', '/nope')).status, 404);
  assert.equal((await h(new Request('https://fn.example/api/app/pair', { method: 'POST', body: '{bad' }))).status, 400);
});

test('Neon HTTP SQL client: endpoint, headers, parameters and type conversion', async () => {
  let seen;
  const fakeFetch = async (url, init) => {
    seen = { url, init };
    return new Response(JSON.stringify({
      fields: [
        { name: 'n', dataTypeID: 23 }, { name: 'used', dataTypeID: 16 }, { name: 'telemetry', dataTypeID: 3802 },
        { name: 'last_seen', dataTypeID: 1184 }, { name: 'id', dataTypeID: 25 },
      ],
      rows: [['7', 't', '{"a":1}', '2026-10-13 12:00:00.5+00', 'WB-001']],
    }), { status: 200 });
  };
  const q = neonHttp('postgresql://u:p@ep-steep-voice-b9a438th-pooler.c-7.eu-central-1.aws.neon.tech/neondb?sslmode=require', fakeFetch);
  const rows = await q('SELECT $1, $2::jsonb', ['x', JSON.stringify({ b: 2 })]);
  assert.equal(seen.url, 'https://api.c-7.eu-central-1.aws.neon.tech/sql');
  assert.equal(seen.init.headers['Neon-Raw-Text-Output'], 'true');
  assert.ok(seen.init.headers['Neon-Connection-String'].startsWith('postgresql://'));
  assert.deepEqual(JSON.parse(seen.init.body).params, ['x', '{"b":2}']);
  assert.deepEqual(rows[0], { n: 7, used: true, telemetry: { a: 1 }, last_seen: '2026-10-13T12:00:00.500Z', id: 'WB-001' });

  const failing = neonHttp('postgresql://u:p@ep-x.c-7.eu-central-1.aws.neon.tech/db', async () => new Response('boom', { status: 500 }));
  await assert.rejects(() => failing('SELECT 1'), /database HTTP 500/);
});
