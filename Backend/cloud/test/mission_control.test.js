// Mission Control service + agent tool loop against pg-mem with the real
// schema and migration. The model is a scripted fake client — no network.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createAgentRunner } from '../lib/agent/agent.js';
import { buildTools, executeTool } from '../lib/agent/tools.js';
import { createApi } from '../lib/core.js';
import { createMissionControl } from '../lib/mission_control.js';
import { createHandler } from '../lib/router.js';
import { frame } from './fixtures.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'a'.repeat(64);
const DEV = `Device WB-001:${SECRET}`;

function setup({ mode = 'simulate', client = null, noKey = false } = {}) {
  const db = newDb();
  db.public.none(SCHEMA);
  db.public.none(MIGRATION);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  let clock = Date.UTC(2026, 9, 24, 20, 0, 0);
  const now = () => clock;
  const query = async (text, params) => (await pool.query(text, params)).rows;
  const env = { REGISTRATION_KEY: REG, AGENT_ACTIONS_MODE: mode, ...(noKey ? {} : { ANTHROPIC_API_KEY: 'test-key' }) };
  let mc = null;
  const api = createApi({ query, now, env, onDeviceSync: (id, t, at, off) => mc.service.onDeviceSync(id, t, at, off) });
  const agentRunner = createAgentRunner({ client: noKey ? null : client, env: noKey ? {} : env, now, query });
  mc = createMissionControl({ query, now, env, authApp: api.authApp, agentRunner });
  return { api, mc, s: mc.service, h: mc.handlers, query, advance: (ms) => { clock += ms; }, now };
}

async function paired(api, code = '12345678') {
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(DEV, { code });
  return `Bearer ${(await api.appPair('1.2.3.4', { code })).body.token}`;
}

const sync = (api, f = frame()) => api.deviceSync(DEV, { telemetry: f });
const spec = { goal: 'DEPART_BY', departureLocal: '07:00', targetEnergyKwh: 6 };
const profile = { tzOffsetMin: 180, tariff: { type: 'FLAT', pricePerKwh: 1.15, currency: 'EGP' } };

test('authorization: every Mission Control route needs a valid app token; scope is the paired device', async () => {
  const { api, h } = setup();
  const bearer = await paired(api);
  for (const [name, fn] of Object.entries(h)) {
    const r = await fn('Bearer bogus-token-bogus-token-bogus-token-xx', {});
    assert.equal(r.status, 401, name);
  }
  assert.equal((await h.profileGet(bearer)).status, 200);
});

test('router exposes Mission Control routes and 404s unknown ones', async () => {
  const { api, mc } = setup();
  const bearer = await paired(api);
  const handle = createHandler(api, mc.handlers);
  const r = await handle(new Request('https://x/api/app/diagnosis', { headers: { authorization: bearer } }));
  assert.equal(r.status, 200);
  assert.equal((await r.json()).diagnosis.findings[0].code, 'NO_TELEMETRY');
  assert.equal((await handle(new Request('https://x/api/app/nope'))).status, 404);
});

test('profile validation and persistence', async () => {
  const { api, h } = setup();
  const bearer = await paired(api);
  assert.equal((await h.profileSet(bearer, { tariff: { type: 'FLAT', pricePerKwh: -1, currency: 'EGP' } })).status, 400);
  assert.equal((await h.profileSet(bearer, { vehicle: { batteryCapacityKwh: 9999 } })).status, 400);
  assert.equal((await h.profileSet(bearer, profile)).status, 200);
  const p = (await h.profileGet(bearer)).body.profile;
  assert.equal(p.configured, true);
  assert.equal(p.tariff.pricePerKwh, 1.15);
});

test('mission: created from live data → AWAITING_APPROVAL with a SIMULATED plan; duplicates deduplicated', async () => {
  const { api, h } = setup();
  const bearer = await paired(api);
  await h.profileSet(bearer, profile);
  await sync(api);
  const r = await h.missionCreate(bearer, { spec });
  assert.equal(r.status, 200);
  const m = r.body.mission;
  assert.equal(m.status, 'AWAITING_APPROVAL');
  assert.equal(m.plan.label, 'SIMULATED');
  assert.equal(m.resolved.powerBasis, 'MEASURED_REAL');
  assert.deepEqual(m.progress.transitions.map((t) => t.to), ['DRAFT', 'VALIDATED', 'SIMULATED', 'AWAITING_APPROVAL']);
  const again = await h.missionCreate(bearer, { spec });
  assert.equal(again.body.duplicate, true);
  assert.equal(again.body.mission.id, m.id);
});

test('mission: missing data stays DRAFT and cannot be approved; invalid spec rejected', async () => {
  const { api, h } = setup();
  const bearer = await paired(api);
  const r = await h.missionCreate(bearer, { spec: { goal: 'DEPART_BY', targetSocPct: 80 } });
  assert.equal(r.body.mission.status, 'DRAFT');
  assert.match(r.body.mission.statusReason, /missing: batteryCapacityKwh/);
  assert.equal((await h.missionTransition(bearer, { id: r.body.mission.id, action: 'approve' })).status, 409);
  assert.equal((await h.missionCreate(bearer, { spec: { goal: 'X' } })).status, 400);
});

test('mission lifecycle: approve (user only) → ACTIVE, monitored on device sync → COMPLETED; one ACTIVE at a time', async () => {
  const { api, h, s, advance } = setup();
  const bearer = await paired(api);
  await sync(api);
  const m = (await h.missionCreate(bearer, { spec })).body.mission;
  assert.equal((await s.transitionMission('WB-001', m.id, 'approve', 'agent')).status, 403, 'agent cannot approve');
  const a = await h.missionTransition(bearer, { id: m.id, action: 'approve' });
  assert.equal(a.body.mission.status, 'ACTIVE');
  assert.equal(a.body.mission.progress.lastSessionWh, 1200, 'energy before activation is not counted');
  const m2 = (await h.missionCreate(bearer, { spec: { ...spec, targetEnergyKwh: 3 } })).body.mission;
  assert.equal((await h.missionTransition(bearer, { id: m2.id, action: 'approve' })).body.reason, 'ANOTHER_MISSION_ACTIVE');

  advance(60000);
  await sync(api, frame({ session: { id: 'S1', energyWh: 4000 } }));
  let cur = (await h.missionsList(bearer)).body.missions.find((x) => x.id === m.id);
  assert.equal(cur.status, 'ACTIVE');
  assert.equal(cur.progress.deliveredWh, 2800);
  advance(60000);
  await sync(api, frame({ session: { id: 'S1', energyWh: 7300 } }));
  cur = (await h.missionsList(bearer)).body.missions.find((x) => x.id === m.id);
  assert.equal(cur.status, 'COMPLETED');
  assert.equal(cur.statusReason, 'TARGET_REACHED');
  assert.equal((await h.missionTransition(bearer, { id: m.id, action: 'resume' })).status, 409, 'terminal');
});

test('stale telemetry and ESP32 offline: ACTIVE mission → NEEDS_INTERVENTION; cannot activate without fresh data', async () => {
  const { api, h, advance } = setup();
  const bearer = await paired(api);
  await sync(api);
  const m = (await h.missionCreate(bearer, { spec })).body.mission;
  await h.missionTransition(bearer, { id: m.id, action: 'approve' });
  advance(5 * 60000); // ESP32 stops syncing
  const cur = (await h.missionsList(bearer)).body.missions.find((x) => x.id === m.id);
  assert.equal(cur.status, 'NEEDS_INTERVENTION');
  assert.equal(cur.statusReason, 'TELEMETRY_STALE');
  assert.equal((await h.missionTransition(bearer, { id: m.id, action: 'resume' })).body.reason, 'TELEMETRY_UNAVAILABLE');
  const overview = (await h.overview(bearer)).body;
  assert.equal(overview.telemetry.freshness, 'STALE');
});

test('physical actions: START impossible; proposals need user approval; simulate mode never sends', async () => {
  const { api, h, s, query } = setup({ mode: 'simulate' });
  const bearer = await paired(api);
  await sync(api);
  assert.equal((await s.proposeAction('WB-001', { action: 'START', reason: 'x' }, 'agent')).body.reason, 'START_REQUIRES_LOCAL_RFID');
  const p = (await s.proposeAction('WB-001', { action: 'STOP', reason: 'target reached' }, 'agent')).body.proposal;
  assert.equal(p.status, 'pending');
  assert.equal((await s.proposeAction('WB-001', { action: 'STOP', reason: 'again' }, 'agent')).body.duplicate, true);
  const d = await h.actionDecide(bearer, { proposalId: p.id, decision: 'approve' });
  assert.equal(d.body.proposal.status, 'simulated');
  assert.equal(d.body.proposal.result.sent, false);
  assert.equal(d.body.proposal.result.reason, 'HARDWARE_INTEGRATION_UNAVAILABLE');
  assert.equal((await query('SELECT * FROM commands')).length, 0, 'nothing queued for the ESP32');
});

test('physical actions (live mode): unsafe commands rejected; approved STOP goes through the existing queue exactly once', async () => {
  const { api, h, s, query, advance } = setup({ mode: 'live' });
  const bearer = await paired(api);
  await sync(api, frame({ charging: { state: 'IDLE', contactor: 'OPEN', faults: [] } }));
  const pause = (await s.proposeAction('WB-001', { action: 'PAUSE', reason: 'x' }, 'agent')).body.proposal;
  const r1 = await h.actionDecide(bearer, { proposalId: pause.id, decision: 'approve' });
  assert.equal(r1.body.reason, 'SAFETY_CHECK_FAILED');
  assert.equal(r1.body.detail, 'INVALID_STATE:IDLE');

  await sync(api, frame({ charging: { state: 'PAUSED', contactor: 'OPEN', faults: ['OVERCURRENT'] } }));
  // The AI can never propose an energizing action (RESUME / START), whatever the state.
  const resume = await s.proposeAction('WB-001', { action: 'RESUME', reason: 'x' }, 'agent');
  assert.equal(resume.status, 403);
  assert.equal(resume.body.reason, 'RESUME_REQUIRES_USER');

  await sync(api);
  const stop = (await s.proposeAction('WB-001', { action: 'STOP', reason: 'user asked' }, 'agent')).body.proposal;
  const a = await h.actionDecide(bearer, { proposalId: stop.id, decision: 'approve' });
  assert.equal(a.body.proposal.status, 'sent');
  const retry = await h.actionDecide(bearer, { proposalId: stop.id, decision: 'approve' });
  assert.equal(retry.body.unchanged, true, 'retry is idempotent');
  const cmds = await query('SELECT id, cmd FROM commands');
  assert.deepEqual(cmds.map((c) => c.cmd), ['STOP_CHARGING']);
  // The ESP32 receives it via the normal sync path and acknowledges.
  const delivered = await api.deviceSync(DEV, { telemetry: frame() });
  assert.equal(delivered.body.commands[0].cmd, 'STOP_CHARGING');
  await api.deviceSync(DEV, { acks: [{ id: cmds[0].id, ok: true }] });
  const list = (await h.actionsList(bearer)).body.actions;
  assert.equal(list.find((x) => x.id === stop.id).command.status, 'ok');

  // Rate limit: a second physical command within 10 s is refused.
  const stop2 = (await s.proposeAction('WB-001', { action: 'PAUSE', reason: 'x' }, 'agent')).body.proposal;
  assert.equal((await h.actionDecide(bearer, { proposalId: stop2.id, decision: 'approve' })).status, 429);
  // Expired proposals cannot be approved.
  advance(3 * 60000);
  await sync(api);
  assert.equal((await h.actionDecide(bearer, { proposalId: stop2.id, decision: 'approve' })).body.reason, 'EXPIRED');
});

test('disabled mode blocks every physical action; stale telemetry blocks approval', async () => {
  const { api, h, s, advance } = setup({ mode: 'disabled' });
  const bearer = await paired(api);
  await sync(api);
  const p = (await s.proposeAction('WB-001', { action: 'STOP', reason: 'x' }, 'agent')).body.proposal;
  assert.equal((await h.actionDecide(bearer, { proposalId: p.id, decision: 'approve' })).body.reason, 'HARDWARE_INTEGRATION_DISABLED');
  const live = setup({ mode: 'live' });
  const b2 = await paired(live.api);
  await sync(live.api);
  live.advance(60000);
  const p2 = (await live.s.proposeAction('WB-001', { action: 'STOP', reason: 'x' }, 'agent')).body.proposal;
  assert.equal((await live.h.actionDecide(b2, { proposalId: p2.id, decision: 'approve' })).body.detail, 'TELEMETRY_NOT_LIVE');
  void advance;
});

test('RFID authorization preserved: Mission Control adds no START path', async () => {
  // Mission Control adds no START path: the only START route remains /api/app/command,
  // which the ESP32 validates against the RFID authId. The agent's tool enum contains
  // START only to return an explicit refusal.
  const tools = buildTools();
  const req = tools.find((t) => t.name === 'request_contactor_state_change');
  assert.ok(req.description.includes('START is impossible'));
  assert.equal(tools.filter((t) => t.kind === 'PHYSICAL_REQUEST').length, 1);
});

test('tool schema validation and audit: invalid model arguments are rejected before running', async () => {
  const { api, s, query } = setup();
  await paired(api);
  const tools = buildTools();
  const bad = await executeTool(tools, s, 'WB-001', 'create_charging_mission', { spec: { goal: 'DEPART_BY', departureLocal: '7 am', deviceId: 'WB-002' } });
  assert.equal(bad.ok, false);
  assert.equal(bad.output.error, 'INVALID_INPUT');
  assert.ok(bad.output.errors.some((e) => /deviceId: unknown field/.test(e)));
  assert.equal((await executeTool(tools, s, 'WB-001', 'drop_tables', {})).output.error, 'UNKNOWN_TOOL');
  const okRun = await executeTool(tools, s, 'WB-001', 'diagnose_fault', {});
  assert.equal(okRun.ok, true);
  const audit = await query('SELECT action, outcome FROM audit_log ORDER BY at');
  assert.ok(audit.some((x) => x.action === 'tool:create_charging_mission' && x.outcome === 'rejected'));
  assert.ok(audit.some((x) => x.action === 'tool:diagnose_fault' && x.outcome === 'ok'));
});

// Scripted fake of client.beta.messages.create.
function fakeClient(script) {
  const calls = [];
  return {
    calls,
    beta: {
      messages: {
        create: async (params) => {
          calls.push(params);
          const step = script[calls.length - 1];
          if (step instanceof Error) throw step;
          return step;
        },
      },
    },
  };
}
const toolUse = (id, name, input) => ({ stop_reason: 'tool_use', content: [{ type: 'tool_use', id, name, input }] });
const say = (text) => ({ stop_reason: 'end_turn', content: [{ type: 'text', text }] });

test('agent: model selects tools, backend validates, proposal created, reply returned', async () => {
  const client = fakeClient([
    toolUse('t1', 'get_wallbox_status', {}),
    toolUse('t2', 'request_contactor_state_change', { action: 'STOP', reason: 'User asked to stop.' }),
    say('I created a STOP proposal. Approve it in the app.'),
  ]);
  const { api, h } = setup({ client });
  const bearer = await paired(api);
  await sync(api);
  const r = await h.agent(bearer, { message: 'Stop charging please', tzOffsetMin: 180 });
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.toolCalls.map((t) => [t.name, t.ok]), [['get_wallbox_status', true], ['request_contactor_state_change', true]]);
  assert.equal(r.body.proposals[0].status, 'pending');
  assert.match(r.body.reply, /proposal/);
  // Tool results were returned to the model with matching ids.
  const last = client.calls[2].messages.at(-1).content[0];
  assert.equal(last.type, 'tool_result');
  assert.equal(last.tool_use_id, 't2');
  assert.equal(client.calls[0].model, 'claude-opus-5-5');
  assert.equal(client.calls[0].tools.some((t) => 'run' in t), false, 'handlers are not sent to the model');
});

test('agent: invalid tool input from the model becomes an error tool_result, not an action', async () => {
  const client = fakeClient([
    toolUse('t1', 'request_contactor_state_change', { action: 'UNLOCK_GPIO', reason: 'x' }),
    say('That action is not available.'),
  ]);
  const { api, h, query } = setup({ client, mode: 'live' });
  const bearer = await paired(api);
  await sync(api);
  const r = await h.agent(bearer, { message: 'toggle the relay pin' });
  assert.equal(r.body.toolCalls[0].ok, false);
  assert.equal(client.calls[1].messages.at(-1).content[0].is_error, true);
  assert.equal((await query('SELECT * FROM action_proposals')).length, 0);
  assert.equal((await query('SELECT * FROM commands')).length, 0);
});

test('agent: model provider failure, no key, bad input and rate limit are handled', async () => {
  const fail = setup({ client: fakeClient([new Error('socket hang up')]) });
  const b1 = await paired(fail.api);
  const r = await fail.h.agent(b1, { message: 'status?' });
  assert.equal(r.status, 502);
  assert.equal(r.body.reason, 'MODEL_PROVIDER_ERROR');

  const none = setup({ noKey: true });
  const b2 = await paired(none.api);
  assert.equal((await none.h.agent(b2, { message: 'hi' })).body.reason, 'AI_UNAVAILABLE');
  assert.equal((await none.h.overview(b2)).body.aiAvailable, false);

  const lim = setup({ client: fakeClient(Array.from({ length: 40 }, () => say('ok'))) });
  const b3 = await paired(lim.api);
  assert.equal((await lim.h.agent(b3, { message: '' })).status, 400);
  for (let i = 0; i < 30; i++) assert.equal((await lim.h.agent(b3, { message: 'hi' })).status, 200);
  assert.equal((await lim.h.agent(b3, { message: 'hi' })).status, 429);
});

test('agent: refusal stops the loop without executing anything', async () => {
  const client = fakeClient([{ stop_reason: 'refusal', content: [] }]);
  const { api, h } = setup({ client });
  const bearer = await paired(api);
  const r = await h.agent(bearer, { message: 'x' });
  assert.equal(r.status, 502);
  assert.equal(r.body.reason, 'MODEL_REFUSED');
  assert.equal(client.calls.length, 1);
});

test('telemetry history and state-change events are recorded on sync (with provenance)', async () => {
  const { api, s, advance } = setup();
  await paired(api);
  await sync(api);
  advance(20000);
  await sync(api); // < 60 s, same state → no new sample
  advance(5000);
  await sync(api, frame({ charging: { state: 'PAUSED', contactor: 'OPEN', faults: [] } }));
  const hist = await s.history('WB-001', 1);
  assert.equal(hist.sampleCount, 2);
  assert.equal(hist.samples[0].provenance, 'REAL');
  assert.equal(hist.avgChargingPowerW, 2300);
  const ev = await s.events('WB-001');
  assert.deepEqual([ev[0].from, ev[0].to], ['CHARGING', 'PAUSED']);
});

test('simulation endpoint keeps SIMULATED results separate from LIVE telemetry', async () => {
  const { api, h } = setup();
  const bearer = await paired(api);
  await h.profileSet(bearer, profile);
  await sync(api);
  const r = await h.simulate(bearer, { spec });
  assert.equal(r.body.label, 'SIMULATED');
  assert.ok(r.body.results.every((x) => x.label === 'SIMULATED'));
  const o = (await h.overview(bearer)).body;
  assert.equal(o.telemetry.freshness, 'LIVE');
  assert.equal(o.telemetry.measurementProvenance, 'REAL');
  assert.equal(o.telemetry.label, undefined, 'live data is never labelled SIMULATED');
});

test('Run 6: offline buffer from the reconnect sync is stored at its original time', async () => {
  const { api, s: svc, query, now } = setup();
  await paired(api);
  const t = now();
  const offline = {
    outageS: 600,
    samples: [
      { ageS: 600, state: 'CHARGING', voltageV: 205.1, currentA: 15.9, powerW: 3100, energyWh: 1200 },
      { ageS: 300, state: 'CHARGING', voltageV: 204.0, currentA: 15.8, powerW: 3080, energyWh: 1460 },
      { ageS: -5, state: 'CHARGING' }, // invalid age: ignored
    ],
    sessions: [],
    events: [],
  };
  const r = await api.deviceSync(DEV, { telemetry: frame(), offline });
  assert.equal(r.status, 200);
  const rows = await query('SELECT at, voltage_v, energy_wh FROM telemetry_samples WHERE device_id = $1 ORDER BY at', ['WB-001']);
  const atMs = rows.map((x) => new Date(x.at).getTime());
  assert.ok(atMs.includes(t - 600000) && atMs.includes(t - 300000), 'buffered samples at t - ageS');
  assert.equal(rows.filter((x) => x.voltage_v === 205.1).length, 1);
  const ev = await query("SELECT detail FROM device_events WHERE device_id = $1 AND kind = 'RECONNECTED'", ['WB-001']);
  assert.equal(ev.length, 1);
  assert.match(ev[0].detail, /offline 600 s; 2 buffered samples synced/);
  const h = await svc.history('WB-001', 1);
  assert.ok(h.sampleCount >= 3, 'history includes the buffered samples');
});
