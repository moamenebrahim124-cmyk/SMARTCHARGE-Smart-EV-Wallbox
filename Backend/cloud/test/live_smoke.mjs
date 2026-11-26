// Live smoke test against the DEPLOYED relay (real internet, real database).
// usage: CLOUD_URL=https://… REGISTRATION_KEY=… node test/live_smoke.mjs
// Uses test devices WB-LIVETEST-1/2 (never the real WB-001).
import { randomBytes } from 'node:crypto';

const BASE = (process.env.CLOUD_URL || '').replace(/\/$/, '');
const REG = process.env.REGISTRATION_KEY || '';
if (!BASE || !REG) throw new Error('set CLOUD_URL and REGISTRATION_KEY');

let pass = 0, fail = 0;
const check = (name, ok, detail = '') => {
  ok ? pass++ : fail++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? ' — ' + detail : ''}`);
};
async function call(method, path, { body, headers = {} } = {}) {
  const t0 = Date.now();
  const r = await fetch(BASE + path, { method, headers: { 'content-type': 'application/json', ...headers }, body: body ? JSON.stringify(body) : undefined });
  let j = null;
  try { j = await r.json(); } catch {}
  return { status: r.status, body: j, ms: Date.now() - t0 };
}

const h = await call('GET', '/api/health');
check('health over HTTPS', h.status === 200 && h.body?.ok, `${h.ms} ms`);

const dev = async (id) => {
  const secret = randomBytes(32).toString('hex');
  const r = await call('POST', '/api/device/register', { body: { deviceId: id, secret, name: id }, headers: { 'x-registration-key': REG } });
  return { r, auth: { authorization: `Device ${id}:${secret}` } };
};
const bad = await call('POST', '/api/device/register', { body: { deviceId: 'WB-LIVETEST-1', secret: 'a'.repeat(64) }, headers: { 'x-registration-key': 'wrong' } });
check('registration with a wrong key is refused', bad.status === 401);
const d1 = await dev('WB-LIVETEST-1');
const d2 = await dev('WB-LIVETEST-2');
check('test devices registered', d1.r.status === 200 && d2.r.status === 200);

const code = String(10000000 + Math.floor(Math.random() * 89999999));
check('device publishes a pairing code', (await call('POST', '/api/device/pair-code', { body: { code }, headers: d1.auth })).status === 200);
check('wrong pairing code refused', (await call('POST', '/api/app/pair', { body: { code: '00000001' } })).status === 401);
const pair = await call('POST', '/api/app/pair', { body: { code } });
check('app pairs with the code', pair.status === 200 && pair.body?.deviceId === 'WB-LIVETEST-1');
check('pairing code is single use', (await call('POST', '/api/app/pair', { body: { code } })).status === 401);
const app = { authorization: `Bearer ${pair.body?.token}` };

const tele = { device: { id: 'WB-LIVETEST-1', name: 'Live test', bootId: 'feedbeef' }, charging: { state: 'READY', contactor: 'OPEN', authId: 'a1b2c3d4' } };
const s1 = await call('POST', '/api/device/sync', { body: { telemetry: tele }, headers: d1.auth });
check('device sync accepted', s1.status === 200, `${s1.ms} ms, pollMs=${s1.body?.pollMs}`);
const st = await call('GET', '/api/app/state', { headers: app });
check('app sees telemetry, wallbox online', st.body?.device?.online === true && st.body?.telemetry?.charging?.authId === 'a1b2c3d4', `${st.ms} ms`);

const cid = `live-${randomBytes(6).toString('hex')}`;
check('app queues START with the local authId', (await call('POST', '/api/app/command', { body: { id: cid, cmd: 'START_CHARGING', args: { authId: 'a1b2c3d4' } }, headers: app })).status === 200);
check('duplicate command id refused', (await call('POST', '/api/app/command', { body: { id: cid, cmd: 'START_CHARGING' }, headers: app })).status === 409);
const other = await call('POST', '/api/device/sync', { body: {}, headers: d2.auth });
check('another wallbox never receives it', Array.isArray(other.body?.commands) && other.body.commands.length === 0);
const s2 = await call('POST', '/api/device/sync', { body: {}, headers: d1.auth });
check('own wallbox receives it once', s2.body?.commands?.length === 1 && s2.body.commands[0].id === cid);
await call('POST', '/api/device/sync', { body: { acks: [{ id: cid, ok: false, reason: 'STALE_AUTHORIZATION' }] }, headers: d1.auth });
const res = await call('GET', `/api/app/command?id=${cid}`, { headers: app });
check('app gets the wallbox acknowledgement', res.body?.status === 'rejected' && res.body?.reason === 'STALE_AUTHORIZATION');

const late = `live-${randomBytes(6).toString('hex')}`;
await call('POST', '/api/app/command', { body: { id: late, cmd: 'STOP_CHARGING' }, headers: app });
console.log('… waiting 16 s for command expiry');
await new Promise((r) => setTimeout(r, 16000));
const s3 = await call('POST', '/api/device/sync', { body: {}, headers: d1.auth });
check('expired command is never delivered', s3.body?.commands?.length === 0);
check('app sees it as expired', (await call('GET', `/api/app/command?id=${late}`, { headers: app })).body?.status === 'expired');
check('no token → 401', (await call('GET', '/api/app/state')).status === 401);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
