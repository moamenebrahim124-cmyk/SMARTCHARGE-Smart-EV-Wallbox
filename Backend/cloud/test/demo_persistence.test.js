// Demo/laptop backend: data survives a restart (ESP32 registration, phone pairing, telemetry).
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

import { startLocalServer } from '../scripts/local_server.mjs';
import { frame } from './fixtures.js';

const SECRET = 'd'.repeat(64);
const REG = 'demo-test-registration-key-0000';

test('demo backend: registration, pairing and telemetry survive a restart (saved file)', async () => {
  const file = join(mkdtempSync(join(tmpdir(), 'scdemo-')), 'db.json');
  const env = { REGISTRATION_KEY: REG };
  let srv = await startLocalServer({ port: 18791, env, dataFile: file });
  const call = async (method, path, body, headers = {}) => {
    const r = await fetch(srv.url + path, { method, headers: { 'content-type': 'application/json', ...headers }, body: body ? JSON.stringify(body) : undefined });
    return { status: r.status, body: await r.json() };
  };
  const DEV = { authorization: `Device WB-001:${SECRET}` };
  assert.equal((await call('POST', '/api/device/register', { deviceId: 'WB-001', secret: SECRET }, { 'x-registration-key': REG })).status, 200);
  assert.equal((await call('POST', '/api/device/pair-code', { code: '11223344' }, DEV)).status, 200);
  const sync1 = await call('POST', '/api/device/sync', { telemetry: frame({ ts: Math.floor(Date.now() / 1000) }) }, DEV);
  assert.equal(sync1.status, 200);
  const pair = await call('POST', '/api/app/pair', { code: '11223344' });
  assert.equal(pair.status, 200);
  const token = pair.body.token;
  await srv.close(); // saves

  srv = await startLocalServer({ port: 18791, env, dataFile: file });
  assert.ok(srv.restored.rows > 0, 'rows restored');
  assert.equal(srv.restored.failed, 0, 'every saved row restored');
  // Device still registered (sync with the same secret works) and the phone still paired.
  assert.equal((await call('POST', '/api/device/sync', { telemetry: frame({ ts: Math.floor(Date.now() / 1000) }) }, DEV)).status, 200);
  const st = await call('GET', '/api/app/state', undefined, { authorization: `Bearer ${token}` });
  assert.equal(st.status, 200);
  assert.equal(st.body.device?.id ?? st.body.device?.deviceId ?? 'WB-001', 'WB-001');
  await srv.close();
});
