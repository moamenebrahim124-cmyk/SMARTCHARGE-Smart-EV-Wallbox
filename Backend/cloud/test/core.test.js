// Backend tests against an in-memory Postgres (pg-mem) with the real schema.sql.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { COMMAND_TTL_MS, PAIR_CODE_TTL_MS, createApi } from '../lib/core.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET_A = 'a'.repeat(64);
const SECRET_B = 'b'.repeat(64);

function setup() {
  const db = newDb();
  db.public.none(SCHEMA);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  let clock = Date.UTC(2026, 9, 13, 12, 0, 0);
  const api = createApi({
    query: async (text, params) => (await pool.query(text, params)).rows,
    now: () => clock,
    env: { REGISTRATION_KEY: REG },
  });
  return { api, advance: (ms) => { clock += ms; } };
}

const devAuth = (id, secret) => `Device ${id}:${secret}`;
const bearer = (t) => `Bearer ${t}`;

async function pairedApp(api, id = 'WB-001', secret = SECRET_A, code = '12345678') {
  assert.equal((await api.registerDevice(REG, { deviceId: id, secret })).status, 200);
  assert.equal((await api.devicePairCode(devAuth(id, secret), { code })).status, 200);
  const r = await api.appPair('1.2.3.4', { code });
  assert.equal(r.status, 200);
  return r.body.token;
}

test('registration requires the deployment key; device auth requires the right secret', async () => {
  const { api } = setup();
  assert.equal((await api.registerDevice('wrong', { deviceId: 'WB-001', secret: SECRET_A })).status, 401);
  assert.equal((await api.registerDevice(REG, { deviceId: 'WB-001', secret: 'short' })).status, 400);
  assert.equal((await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET_A })).status, 200);
  assert.equal((await api.deviceSync(devAuth('WB-001', SECRET_B), {})).status, 401);
  assert.equal((await api.deviceSync('', {})).status, 401);
  assert.equal((await api.deviceSync(devAuth('WB-001', SECRET_A), {})).status, 200);
});

test('pairing: one-time code issues a token; reuse, expiry and wrong codes fail', async () => {
  const { api, advance } = setup();
  const token = await pairedApp(api);
  assert.ok(token.length >= 32);
  assert.equal((await api.appPair('1.2.3.4', { code: '12345678' })).status, 401, 'code is single use');
  await api.devicePairCode(devAuth('WB-001', SECRET_A), { code: '87654321' });
  advance(PAIR_CODE_TTL_MS + 1000);
  assert.equal((await api.appPair('1.2.3.4', { code: '87654321' })).status, 401, 'expired code');
  assert.equal((await api.appState('Bearer not-a-real-token-but-long-enough-xxxxxxx')).status, 401);
  assert.equal((await api.appState(bearer(token))).status, 200);
});

test('pairing brute force is rate limited per IP', async () => {
  const { api } = setup();
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET_A });
  for (let i = 0; i < 10; i++) assert.equal((await api.appPair('9.9.9.9', { code: String(10000000 + i) })).status, 401);
  assert.equal((await api.appPair('9.9.9.9', { code: '10000099' })).status, 429);
  assert.equal((await api.appPair('8.8.8.8', { code: '10000099' })).status, 401, 'other IPs unaffected');
});

test('cross-device access is impossible: a token only sees and commands its own wallbox', async () => {
  const { api } = setup();
  const tokenA = await pairedApp(api, 'WB-001', SECRET_A, '11111111');
  await pairedApp(api, 'WB-002', SECRET_B, '22222222');
  await api.deviceSync(devAuth('WB-002', SECRET_B), { telemetry: { device: { id: 'WB-002', name: 'Neighbour' } } });
  const s = await api.appState(bearer(tokenA));
  assert.equal(s.body.device.id, 'WB-001');
  assert.notEqual(s.body.telemetry?.device?.id, 'WB-002');

  await api.appCommand(bearer(tokenA), { id: 'cmd-aaaaaaaa', cmd: 'STOP_CHARGING' });
  const b = await api.deviceSync(devAuth('WB-002', SECRET_B), {});
  assert.deepEqual(b.body.commands, [], 'WB-002 never receives WB-001 commands');
  // WB-002 cannot acknowledge WB-001's command either.
  await api.deviceSync(devAuth('WB-002', SECRET_B), { acks: [{ id: 'cmd-aaaaaaaa', ok: true }] });
  assert.equal((await api.appCommandStatus(bearer(tokenA), 'cmd-aaaaaaaa')).body.status, 'pending');
});

test('duplicate command ids are rejected; unknown commands are rejected', async () => {
  const { api } = setup();
  const t = await pairedApp(api);
  assert.equal((await api.appCommand(bearer(t), { id: 'cmd-dup-0001', cmd: 'STOP_CHARGING' })).status, 200);
  const dup = await api.appCommand(bearer(t), { id: 'cmd-dup-0001', cmd: 'STOP_CHARGING' });
  assert.equal(dup.status, 409);
  assert.equal(dup.body.reason, 'DUPLICATE');
  assert.equal((await api.appCommand(bearer(t), { id: 'cmd-bad-0001', cmd: 'OPEN_CONTACTOR_NOW' })).status, 400);
  assert.equal((await api.appCommand(bearer(t), { id: 'x', cmd: 'STOP_CHARGING' })).status, 400);
});

test('commands expire after 15 s and are never delivered late', async () => {
  const { api, advance } = setup();
  const t = await pairedApp(api);
  await api.appCommand(bearer(t), { id: 'cmd-late-001', cmd: 'START_CHARGING', args: { authId: 'deadbeef' } });
  advance(COMMAND_TTL_MS + 1);
  const sync = await api.deviceSync(devAuth('WB-001', SECRET_A), {});
  assert.deepEqual(sync.body.commands, [], 'expired command not delivered');
  const st = await api.appCommandStatus(bearer(t), 'cmd-late-001');
  assert.equal(st.body.status, 'expired');
});

test('delivery once + acknowledgement round trip, incl. device rejection reason', async () => {
  const { api } = setup();
  const t = await pairedApp(api);
  await api.appCommand(bearer(t), { id: 'cmd-start-01', cmd: 'START_CHARGING', args: { authId: 'abcd1234' } });
  const s1 = await api.deviceSync(devAuth('WB-001', SECRET_A), {});
  assert.equal(s1.body.commands.length, 1);
  assert.deepEqual(s1.body.commands[0].args, { authId: 'abcd1234' });
  assert.ok(s1.body.commands[0].expiresAt > s1.body.now);
  const s2 = await api.deviceSync(devAuth('WB-001', SECRET_A), {});
  assert.deepEqual(s2.body.commands, [], 'delivered only once');
  assert.equal((await api.appCommandStatus(bearer(t), 'cmd-start-01')).body.status, 'delivered');
  await api.deviceSync(devAuth('WB-001', SECRET_A), { acks: [{ id: 'cmd-start-01', ok: false, reason: 'STALE_AUTHORIZATION' }] });
  const st = await api.appCommandStatus(bearer(t), 'cmd-start-01');
  assert.equal(st.body.status, 'rejected');
  assert.equal(st.body.reason, 'STALE_AUTHORIZATION');
});

test('availability: online while syncing, offline after 25 s; watched devices poll fast', async () => {
  const { api, advance } = setup();
  const t = await pairedApp(api);
  let s = await api.appState(bearer(t));
  assert.equal(s.body.device.online, false, 'never synced yet');
  const sync = await api.deviceSync(devAuth('WB-001', SECRET_A), {
    telemetry: { device: { id: 'WB-001', bootId: 'c0ffee01' }, charging: { state: 'IDLE', contactor: 'OPEN' } },
  });
  assert.equal(sync.body.pollMs, 1500, 'app is watching → fast sync');
  s = await api.appState(bearer(t));
  assert.equal(s.body.device.online, true);
  assert.equal(s.body.device.bootId, 'c0ffee01');
  assert.equal(s.body.telemetry.charging.contactor, 'OPEN');
  advance(26000);
  s = await api.appState(bearer(t));
  assert.equal(s.body.device.online, false, 'no sync for 26 s → offline');
  advance(31000);
  const idle = await api.deviceSync(devAuth('WB-001', SECRET_A), {});
  assert.equal(idle.body.pollMs, 10000, 'nobody watching → slow sync');
});
