// AI advisory-only + provenance tests (2026-11-26). MOCK model only: a scripted
// fake Gemini client, no network, no key.
//  * the assistant can never queue an energizing command (START / RESUME), even
//    in live mode and even if the user approves;
//  * every reply carries deterministic evidence (REAL / UNVERIFIED / SIMULATED /
//    USER_ENTERED / UNKNOWN) derived from the tools that actually ran;
//  * battery-% claims the user did not make are flagged and corrected;
//  * API keys come only from the environment.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { newDb } from 'pg-mem';

import { createAgentRunner, createModelAdapter } from '../lib/agent/agent.js';
import { annotateReply, buildEvidence, socClaimGuard } from '../lib/agent/evidence.js';
import { createApi } from '../lib/core.js';
import { createMissionControl, ENERGIZING_ACTIONS } from '../lib/mission_control.js';
import { assessTelemetry } from '../lib/telemetry.js';
import { frame, T0 } from './fixtures.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'b'.repeat(64);
const DEV = `Device WB-001:${SECRET}`;

function fakeGemini(script) {
  const calls = [];
  return {
    calls,
    models: {
      generateContent: async (params) => {
        calls.push(params);
        const step = script[calls.length - 1];
        if (step === undefined) throw new Error('script exhausted');
        return step;
      },
    },
  };
}
const fnCall = (name, args) => ({
  candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ functionCall: { name, args } }] } }],
});
const say = (text) => ({ candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ text }] } }] });

async function setup(script, { mode = 'live', telemetry = frame() } = {}) {
  const db = newDb();
  db.public.none(SCHEMA);
  db.public.none(MIGRATION);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (text, params) => (await pool.query(text, params)).rows;
  const now = () => T0;
  const env = { REGISTRATION_KEY: REG, AGENT_ACTIONS_MODE: mode, GEMINI_API_KEY: 'fake-key-for-tests-only' };
  let mc = null;
  const api = createApi({ query, now, env, onDeviceSync: (id, t, at) => mc.service.onDeviceSync(id, t, at) });
  mc = createMissionControl({ query, now, env, authApp: api.authApp, agentRunner: createAgentRunner({ geminiClient: fakeGemini(script), env, now, query }) });
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(DEV, { code: '12345678' });
  const bearer = `Bearer ${(await api.appPair('1.2.3.4', { code: '12345678' })).body.token}`;
  await api.deviceSync(DEV, { telemetry });
  return { h: mc.handlers, s: mc.service, query, bearer };
}

// ───────────── advisory only ─────────────

test('energizing actions are never proposable by the AI (START, RESUME)', async () => {
  assert.deepEqual([...ENERGIZING_ACTIONS], ['START', 'RESUME']);
  const { s } = await setup([], { telemetry: frame({ charging: { state: 'PAUSED', contactor: 'OPEN', rfid: 'AUTHENTICATED', faults: [] } }) });
  const r = await s.proposeAction('WB-001', { action: 'RESUME', reason: 'cheap tariff now' }, 'agent');
  assert.equal(r.status, 403);
  assert.equal(r.body.reason, 'RESUME_REQUIRES_USER');
  const st = await s.proposeAction('WB-001', { action: 'START', reason: 'x' }, 'agent');
  assert.equal(st.body.reason, 'START_REQUIRES_LOCAL_RFID');
});

test('[mock] live mode: the agent asking to RESUME queues nothing for the ESP32', async () => {
  const paused = frame({ charging: { state: 'PAUSED', contactor: 'OPEN', rfid: 'AUTHENTICATED', faults: [] } });
  const { h, query, bearer } = await setup(
    [fnCall('request_contactor_state_change', { action: 'RESUME', reason: 'tariff is low now' }), say('I cannot resume charging; press RESUME in the app.')],
    { telemetry: paused },
  );
  const r = await h.agent(bearer, { message: 'Resume charging please', tzOffsetMin: 120 });
  assert.equal(r.status, 200);
  assert.equal(r.body.advisoryOnly, true);
  assert.equal(r.body.toolCalls[0].ok, false);
  assert.equal(r.body.toolCalls[0].output.reason, 'RESUME_REQUIRES_USER');
  assert.deepEqual(r.body.proposals, []);
  assert.equal((await query('SELECT * FROM action_proposals')).length, 0);
  assert.equal((await query('SELECT * FROM commands')).length, 0, 'nothing queued for the ESP32');
});

test('[mock] live mode: an approved AI STOP is queued with an "ai-" ID (the ESP32 only lets that origin STOP/PAUSE)', async () => {
  const { h, query, bearer } = await setup([fnCall('request_contactor_state_change', { action: 'STOP', reason: 'user asked' }), say('Proposed a stop; approve it in the app.')]);
  const r = await h.agent(bearer, { message: 'stop charging', tzOffsetMin: 120 });
  const p = r.body.proposals[0];
  assert.equal(p.status, 'pending');
  const d = await h.actionDecide(bearer, { proposalId: p.id, decision: 'approve' });
  assert.equal(d.body.proposal.status, 'sent');
  const cmds = await query('SELECT id, cmd FROM commands');
  assert.equal(cmds.length, 1);
  assert.equal(cmds[0].cmd, 'STOP_CHARGING');
  assert.match(cmds[0].id, /^ai-/);
});

test('tool schema and system prompt describe the AI as de-energize-only', async () => {
  const { SYSTEM_PROMPT } = await import('../lib/agent/agent.js');
  assert.match(SYSTEM_PROMPT, /never start or resume charging/i);
  assert.match(SYSTEM_PROMPT, /never energize the relay\/contactor/i);
  const { buildTools } = await import('../lib/agent/tools.js');
  const t = buildTools().find((x) => x.name === 'request_contactor_state_change');
  assert.match(t.description, /STOP or PAUSE/);
  assert.match(t.description, /START is impossible/);
  assert.match(t.description, /RESUME is impossible/);
});

// ───────────── evidence / provenance ─────────────

test('evidence: calibrated meter = REAL, nominal CT = UNVERIFIED, simulated meter = SIMULATED, offline = UNKNOWN', () => {
  const st = (o) => [{ name: 'get_wallbox_status', ok: true, output: o }];
  assert.equal(buildEvidence(st({ freshness: 'LIVE', measurementProvenance: 'REAL' }))[0].provenance, 'REAL');
  assert.equal(buildEvidence(st({ freshness: 'LIVE', measurementProvenance: 'UNVERIFIED' }))[0].provenance, 'UNVERIFIED');
  assert.equal(buildEvidence(st({ freshness: 'LIVE', measurementProvenance: 'SIMULATED' }))[0].provenance, 'SIMULATED');
  assert.equal(buildEvidence(st({ freshness: 'OFFLINE', measurementProvenance: 'REAL' }))[0].provenance, 'UNKNOWN');
  assert.equal(buildEvidence(st({ freshness: 'STALE', measurementProvenance: 'bogus' }))[0].provenance, 'UNKNOWN');
});

test('evidence: Digital Twin = SIMULATED, profile = USER_ENTERED, failed tools contribute nothing', () => {
  const ev = buildEvidence([
    { name: 'compare_charging_strategies', ok: true, output: {} },
    { name: 'get_tariff_configuration', ok: true, output: { configured: true } },
    { name: 'create_charging_mission', ok: true, output: {} },
    { name: 'get_recent_telemetry', ok: false, output: { error: 'X' } },
  ]);
  assert.deepEqual(ev.map((e) => [e.source, e.provenance]), [
    ['DIGITAL_TWIN', 'SIMULATED'], ['PROFILE', 'USER_ENTERED'], ['MISSION_INPUTS', 'USER_ENTERED'],
  ]);
  assert.equal(buildEvidence([{ name: 'get_tariff_configuration', ok: true, output: { configured: false } }])[0].provenance, 'UNKNOWN');
});

test('[mock] agent reply carries evidence from the tools that ran (REAL telemetry + SIMULATED twin)', async () => {
  const { h, bearer } = await setup([
    fnCall('get_wallbox_status', {}),
    fnCall('compare_charging_strategies', { spec: { goal: 'ESTIMATE', targetEnergyKwh: 10 } }),
    say('Measured 2.3 kW (REAL). The Digital Twin (SIMULATED) estimates about 4.3 h for 10 kWh.'),
  ]);
  const r = await h.agent(bearer, { message: 'How long for 10 kWh?', tzOffsetMin: 120 });
  assert.equal(r.status, 200);
  const bySource = Object.fromEntries(r.body.evidence.map((e) => [e.source, e.provenance]));
  assert.equal(bySource.WALLBOX_TELEMETRY, 'REAL');
  assert.equal(bySource.DIGITAL_TWIN, 'SIMULATED');
  assert.deepEqual(r.body.claimGuard.socClaimsFlagged, []);
});

// ───────────── battery SoC claim guard ─────────────

test('SoC guard: a battery % the user never gave is flagged and corrected', () => {
  const g = socClaimGuard('Your battery is at 45% right now.', ['How long will charging take?']);
  assert.equal(g.ok, false);
  assert.deepEqual(g.flagged, [45]);
  assert.match(g.note, /cannot read your car's battery level/);
});

test('SoC guard: user-stated percentages, power factor and cost percentages are not flagged', () => {
  assert.equal(socClaimGuard('From 20% to 80% battery you need about 30 kWh.', ['my battery is 20%, I want 80']).ok, true);
  assert.equal(socClaimGuard('Power factor is 98% and 60 % of the cost is at peak.', ['status?']).ok, true);
});

test('SoC guard: Arabic reply and Arabic-Indic digits', () => {
  const g = socClaimGuard('نسبة البطارية الآن ٤٥٪ تقريباً.', ['كم يستغرق الشحن؟']);
  assert.equal(g.ok, false);
  assert.deepEqual(g.flagged, [45]);
  assert.match(g.note, /لا يستطيع قراءة نسبة بطارية السيارة/);
});

test('[mock] agent inventing a battery % gets the correction appended and audited', async () => {
  const { h, query, bearer } = await setup([fnCall('get_wallbox_status', {}), say('Charging at 2.3 kW. Your battery should be at 64% by now.')]);
  const r = await h.agent(bearer, { message: 'How is it going?', tzOffsetMin: 120 });
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.claimGuard.socClaimsFlagged, [64]);
  assert.match(r.body.reply, /not a measurement/);
  const audit = await query("SELECT * FROM audit_log WHERE action = 'claim_guard'");
  assert.equal(audit.length, 1);
});

test('annotateReply leaves a clean reply untouched', () => {
  const a = annotateReply({ reply: 'Grid present, 230 V.', toolCalls: [], userTexts: ['status'] });
  assert.equal(a.reply, 'Grid present, 230 V.');
  assert.deepEqual(a.evidence, []);
});

// ───────────── secrets / telemetry contract ─────────────

test('API keys come only from the environment; no key = AI unavailable (deterministic features still work)', () => {
  assert.equal(createModelAdapter({ env: {} }).available, false);
  assert.equal(createModelAdapter({ env: { AGENT_PROVIDER: 'anthropic' } }).available, false);
  const src = ['agent.js', 'gemini.js', 'anthropic.js'].map((f) => readFileSync(new URL(`../lib/agent/${f}`, import.meta.url), 'utf8')).join('\n');
  assert.doesNotMatch(src, /AIza[0-9A-Za-z_-]{20,}/, 'no Google API key literal in source');
  assert.doesNotMatch(src, /sk-ant-[0-9A-Za-z_-]{10,}/, 'no Anthropic key literal in source');
});

test('telemetry: firmware 1.7 coil output fields pass through; older firmware gives null', () => {
  const t = frame();
  t.device.hw = { ...t.device.hw, relayOutput: 'OFF', relayBlock: 'HW_DISABLED' };
  const a = assessTelemetry({ telemetry: t, last_seen: new Date(T0) }, T0);
  assert.equal(a.hardware.relayOutput, 'OFF');
  assert.equal(a.hardware.relayBlock, 'HW_DISABLED');
  const old = assessTelemetry({ telemetry: frame(), last_seen: new Date(T0) }, T0);
  assert.equal(old.hardware.relayOutput, null);
});
