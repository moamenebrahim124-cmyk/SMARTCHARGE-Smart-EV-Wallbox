// Isolation proof (backend): SIM-origin commands never reach the physical wallbox.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createApi } from '../lib/core.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'a'.repeat(64);
const dev = `Device WB-001:${SECRET}`;

async function setup() {
  const db = newDb();
  db.public.none(SCHEMA);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const logs = [];
  const api = createApi({
    query: async (text, params) => (await pool.query(text, params)).rows,
    now: () => Date.UTC(2026, 9, 26, 12, 0, 0),
    env: { REGISTRATION_KEY: REG },
    log: (l) => logs.push(l),
  });
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(dev, { code: '12345678' });
  const { token } = (await api.appPair('1.2.3.4', { code: '12345678' })).body;
  return { api, logs, bearer: `Bearer ${token}` };
}

test('SIM-origin command is rejected with 403, logged, and never delivered to the device', async () => {
  const { api, logs, bearer } = await setup();
  const r = await api.appCommand(bearer, { id: 'sim-cmd-000001', cmd: 'START_CHARGING', origin: 'SIM' });
  assert.equal(r.status, 403);
  assert.equal(r.body.reason, 'SIM_ORIGIN_REJECTED');
  assert.equal(logs.length, 1);
  assert.match(logs[0], /REJECTED origin=SIM cmd=START_CHARGING device=WB-001/);
  const sync = await api.deviceSync(dev, {});
  assert.deepEqual(sync.body.commands, [], 'nothing queued for the ESP32');
  assert.equal((await api.appCommandStatus(bearer, 'sim-cmd-000001')).status, 404, 'never stored');
});

test('any non-REAL origin is rejected; REAL and legacy (no origin) commands are queued', async () => {
  const { api, bearer } = await setup();
  assert.equal((await api.appCommand(bearer, { id: 'odd-origin-01', cmd: 'STOP_CHARGING', origin: 'sim' })).status, 403);
  assert.equal((await api.appCommand(bearer, { id: 'real-cmd-0001', cmd: 'STOP_CHARGING', origin: 'REAL' })).status, 200);
  assert.equal((await api.appCommand(bearer, { id: 'legacy-cmd-01', cmd: 'STOP_CHARGING' })).status, 200);
  const sync = await api.deviceSync(dev, {});
  assert.deepEqual(sync.body.commands.map((c) => c.id).sort(), ['legacy-cmd-01', 'real-cmd-0001']);
});
