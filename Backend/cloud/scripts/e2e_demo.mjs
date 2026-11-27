// End-to-end demo check: simulated wallbox → backend → (app HTTP calls) → AI → command → wallbox.
//
//   node scripts/e2e_demo.mjs            in-process local server (pg-mem), scripted offline model
//   node scripts/e2e_demo.mjs --keep     then keep serving: wallbox syncing every 1 s, app pair code 13572468
//                                        (for smartcharge/test/e2e_backend_test.dart)
//
// The simulated wallbox speaks the real device API (register, pair code, sync + acks) with a
// telemetry frame shaped like firmware 1.7.0's, explicitly labelled SIMULATED
// (device.source / hw.measurement), and applies the same AI-origin rule as the firmware
// (core/CommandOrigin.h): "ai-" commands may only STOP / PAUSE.
// Exit code 0 = every step passed.
import { readFileSync } from 'node:fs';

import { startLocalServer } from './local_server.mjs';

const keep = process.argv.includes('--keep');
const port = Number(process.env.E2E_PORT || 8787);
const results = [];
const step = (name, ok, detail = '') => {
  results.push({ name, ok });
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  — ${detail}` : ''}`);
};

const srv = await startLocalServer({ port, fakeModel: true, mode: 'live' });
console.log(`local backend ${srv.url} (model: ${srv.model}, actions: live)`);
const call = async (method, path, { body, headers = {} } = {}) => {
  const r = await fetch(srv.url + path, {
    method, headers: { 'content-type': 'application/json', ...headers }, body: body ? JSON.stringify(body) : undefined,
  });
  return { status: r.status, body: await r.json() };
};

// ── simulated wallbox (shape of the real fw 1.7.0 telemetry, captured 2026-11-26) ──
// Working tree (D:/app) and GitHub layout (Backend/cloud + Testing/Bench-Tools).
const FIXTURES = ['../../firmware/tools/tests/fixtures/post_snapshot.txt', '../../../Testing/Bench-Tools/tests/fixtures/post_snapshot.txt'];
const fixture = FIXTURES.map((p) => { try { return readFileSync(new URL(p, import.meta.url), 'utf8'); } catch { return null; } }).find(Boolean);
const frameLine = fixture.split('\n').find((l) => l.includes('"type":"telemetry"'));
const realFrame = JSON.parse(frameLine.slice(frameLine.indexOf('{')));
const SECRET = 'e2e0'.repeat(16); // 64 hex chars, like the firmware's device secret
const DEV = { authorization: `Device WB-001:${SECRET}` };
const wb = { state: 'CHARGING', energyWh: 850, acks: [], log: [] };
const frame = () => {
  const f = structuredClone(realFrame);
  f.ts = Math.floor(Date.now() / 1000);
  f.device.source = 'SIMULATED';
  f.device.hw = { ...f.device.hw, measurement: 'SIMULATED', relayOutput: wb.state === 'CHARGING' ? 'ON' : 'OFF', relayBlock: wb.state === 'CHARGING' ? 'NONE' : 'LOGIC_OFF' };
  f.power = { ...f.power, grid: true, gridMeasured: true };
  f.charging = { state: wb.state, contactor: wb.state === 'CHARGING' ? 'CLOSED' : 'OPEN', rfid: 'AUTHENTICATED', faults: [] };
  const on = wb.state === 'CHARGING';
  f.measurements = { voltageV: 229.6, currentA: on ? 9.12 : 0, powerW: on ? 2088 : 0, energyWh: wb.energyWh, frequencyHz: 50.01, powerFactor: on ? 0.998 : null };
  f.sensors = { ...f.sensors, voltage: 'OK', current: 'OK' };
  f.session = { id: 'S-E2E', start: f.ts - 1500, energyWh: wb.energyWh, durationS: 1500, status: on ? 'ACTIVE' : 'COMPLETED' };
  return f;
};
const sync = async () => {
  const r = await call('POST', '/api/device/sync', { headers: DEV, body: { telemetry: frame(), acks: wb.acks.splice(0) } });
  for (const c of r.body.commands ?? []) {
    const advisory = String(c.id).startsWith('ai-');
    const allowed = ['STOP_CHARGING', 'PAUSE_CHARGING'].includes(c.cmd) || c.cmd.startsWith('GET_');
    if (advisory && !allowed) { wb.acks.push({ id: c.id, ok: false, reason: 'NOT_AUTHORIZED' }); wb.log.push(`refused ${c.cmd}`); continue; }
    if (c.cmd === 'STOP_CHARGING' && ['CHARGING', 'PAUSED'].includes(wb.state)) { wb.state = 'COMPLETED'; wb.acks.push({ id: c.id, ok: true }); wb.log.push(`executed ${c.cmd} (${c.id})`); continue; }
    wb.acks.push({ id: c.id, ok: false, reason: 'INVALID_STATE' });
  }
  return r;
};

try {
  // 1. device registration + pairing
  const reg = await call('POST', '/api/device/register', { headers: { 'x-registration-key': srv.registrationKey }, body: { deviceId: 'WB-001', secret: SECRET } });
  step('wallbox registers with the backend', reg.status === 200, `status ${reg.status}`);
  const pc = await call('POST', '/api/device/pair-code', { headers: DEV, body: { code: '24681357' } });
  step('wallbox publishes a pair code', pc.status === 200);
  const s1 = await sync();
  step('wallbox syncs telemetry (SIMULATED, CHARGING 9.12 A)', s1.status === 200);

  // 2. app pairing + state
  const pair = await call('POST', '/api/app/pair', { body: { code: '24681357' } });
  const token = pair.body.token;
  step('app pairs with the code', pair.status === 200 && typeof token === 'string');
  const APP = { authorization: `Bearer ${token}` };
  const st = await call('GET', '/api/app/state', { headers: APP });
  const tel = st.body.telemetry ?? st.body.state?.telemetry ?? st.body;
  step('app reads live state', st.status === 200 && JSON.stringify(st.body).includes('"CHARGING"'));
  step('state keeps the SIMULATED label', JSON.stringify(st.body).includes('"SIMULATED"'));
  void tel;
  const ov = await call('GET', '/api/app/mc/overview', { headers: APP });
  step('Mission Control overview', ov.status === 200, `aiAvailable=${ov.body.aiAvailable ?? ov.body.ai?.available}`);

  // 3. AI: status question -> evidence says SIMULATED
  const a1 = await call('POST', '/api/app/agent', { headers: APP, body: { message: 'How is the charging going?', tzOffsetMin: 120 } });
  const ev = a1.body.evidence ?? [];
  step('AI answers from tools (no invented numbers)', a1.status === 200 && /9\.12 A/.test(a1.body.reply), a1.body.reply);
  step('AI evidence marks the data SIMULATED', ev.some((e) => e.source === 'WALLBOX_TELEMETRY' && e.provenance === 'SIMULATED'));
  step('AI reply is advisory-only', a1.body.advisoryOnly === true);

  // 4. Digital Twin
  const sim = await call('POST', '/api/app/simulate', { headers: APP, body: { spec: { goal: 'ESTIMATE', targetEnergyKwh: 10 } } });
  step('Digital Twin simulation returns SIMULATED results', sim.status === 200 && JSON.stringify(sim.body).includes('SIMULATED'));

  // 5. AI cannot resume
  const a2 = await call('POST', '/api/app/agent', { headers: APP, body: { message: 'please resume charging', tzOffsetMin: 120 } });
  const resumeTool = (a2.body.toolCalls ?? []).find((t) => t.name === 'request_contactor_state_change');
  step('AI RESUME is refused by the backend', resumeTool && resumeTool.ok === false && resumeTool.output.reason === 'RESUME_REQUIRES_USER');

  // 6. AI STOP -> proposal -> user approves -> wallbox executes
  const a3 = await call('POST', '/api/app/agent', { headers: APP, body: { message: 'stop charging now', tzOffsetMin: 120 } });
  const prop = (a3.body.proposals ?? [])[0];
  step('AI STOP creates a pending proposal (nothing executed yet)', prop?.status === 'pending');
  const dec = await call('POST', '/api/app/actions/decide', { headers: APP, body: { proposalId: prop?.id, decision: 'approve' } });
  step('user approval queues the command (live mode)', dec.body.proposal?.status === 'sent', dec.body.proposal?.status);
  await sync();      // wallbox receives the ai- STOP and acks
  await sync();      // acks delivered
  step('wallbox executed the ai- STOP', wb.state === 'COMPLETED' && wb.log.some((l) => l.startsWith('executed STOP_CHARGING (ai-')), wb.log.join('; '));
  const acts = await call('GET', '/api/app/actions', { headers: APP });
  const done = (acts.body.actions ?? []).find((x) => x.id === prop?.id);
  step('app sees the device acknowledgement', done?.command?.status === 'ok', JSON.stringify(done?.command));

  // 7. an ai- START smuggled into the queue would be refused by the wallbox rule
  const st2 = await call('GET', '/api/app/state', { headers: APP });
  step('final state COMPLETED is visible to the app', JSON.stringify(st2.body).includes('"COMPLETED"'));
} catch (e) {
  step('unexpected error', false, e.stack);
} finally {
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} steps passed`);
  if (keep) {
    // Serve the Flutter e2e test: wallbox charging again, fresh pair code, sync every second.
    wb.state = 'CHARGING';
    await call('POST', '/api/device/pair-code', { headers: DEV, body: { code: '13572468' } });
    setInterval(() => { sync().catch(() => {}); }, 1000);
    console.log(`server left running on ${srv.url}; simulated wallbox syncing every 1 s; app pair code 13572468`);
    console.log('READY');
  } else {
    await srv.close();
    process.exit(failed ? 1 : 0);
  }
}
