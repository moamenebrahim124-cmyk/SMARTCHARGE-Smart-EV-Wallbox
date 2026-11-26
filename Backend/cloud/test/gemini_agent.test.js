// MOCK tests for the Gemini adapter: a scripted fake of
// client.models.generateContent — no network, no real model.
// The real-model check is separate: `npm run test:gemini-live` (opt-in).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { ApiError } from '@google/genai';
import { newDb } from 'pg-mem';

import { createAgentRunner, createModelAdapter } from '../lib/agent/agent.js';
import { classifyGeminiError, DEFAULT_GEMINI_MODEL } from '../lib/agent/gemini.js';
import { createApi } from '../lib/core.js';
import { createMissionControl } from '../lib/mission_control.js';
import { frame } from './fixtures.js';

const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const REG = 'test-registration-key-0123456789abcdef';
const SECRET = 'a'.repeat(64);
const DEV = `Device WB-001:${SECRET}`;
const FAKE_KEY = 'fake-gemini-key-must-never-leak-0000';

function fakeGemini(script) {
  const calls = [];
  return {
    calls,
    models: {
      generateContent: async (params) => {
        calls.push(structuredClone(params));
        const step = script[calls.length - 1];
        if (step instanceof Error) throw step;
        if (step === undefined) throw new Error('script exhausted');
        return step;
      },
    },
  };
}
const fnCall = (name, args, id) => ({
  candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ functionCall: { name, args, ...(id ? { id } : {}) }, thoughtSignature: 'sig-1' }] } }],
});
const say = (text) => ({ candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ text }] } }] });
const finish = (reason, parts = []) => ({ candidates: [{ finishReason: reason, content: { role: 'model', parts } }] });

async function setup(script, { mode = 'simulate' } = {}) {
  const db = newDb();
  db.public.none(SCHEMA);
  db.public.none(MIGRATION);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (text, params) => (await pool.query(text, params)).rows;
  const now = () => Date.UTC(2026, 9, 24, 20, 0, 0);
  const env = { REGISTRATION_KEY: REG, AGENT_ACTIONS_MODE: mode, GEMINI_API_KEY: FAKE_KEY };
  const gemini = fakeGemini(script);
  let mc = null;
  const api = createApi({ query, now, env, onDeviceSync: (id, t, at) => mc.service.onDeviceSync(id, t, at) });
  mc = createMissionControl({ query, now, env, authApp: api.authApp, agentRunner: createAgentRunner({ geminiClient: gemini, env, now, query }) });
  await api.registerDevice(REG, { deviceId: 'WB-001', secret: SECRET });
  await api.devicePairCode(DEV, { code: '12345678' });
  const bearer = `Bearer ${(await api.appPair('1.2.3.4', { code: '12345678' })).body.token}`;
  await api.deviceSync(DEV, { telemetry: frame() });
  return { h: mc.handlers, gemini, query, bearer };
}

test('[mock] provider selection: GEMINI_API_KEY → Gemini with the verified default model; no key → unavailable', () => {
  const g = createModelAdapter({ env: { GEMINI_API_KEY: 'x' } });
  assert.equal(g.provider, 'gemini');
  assert.equal(g.model, DEFAULT_GEMINI_MODEL);
  assert.equal(g.available, true);
  assert.equal(createModelAdapter({ env: { GEMINI_API_KEY: 'x', GEMINI_MODEL: 'gemini-2.5-flash-lite' } }).model, 'gemini-2.5-flash-lite');
  assert.equal(createModelAdapter({ env: {} }).available, false);
  assert.equal(createModelAdapter({ env: { AGENT_PROVIDER: 'anthropic', GEMINI_API_KEY: 'x' } }).provider, 'anthropic');
});

test('[mock] success: tool call → validated execution → functionResponse with id; model content echoed (thought signature kept)', async () => {
  const { h, gemini, bearer } = await setup([fnCall('get_wallbox_status', {}, 'call-1'), say('Charging at 2.30 kW (REAL, LIVE).')]);
  const r = await h.agent(bearer, { message: 'Status?', tzOffsetMin: 180 });
  assert.equal(r.status, 200);
  assert.equal(r.body.provider, 'gemini');
  assert.match(r.body.reply, /2.30 kW/);
  assert.deepEqual(r.body.toolCalls.map((t) => [t.name, t.ok]), [['get_wallbox_status', true]]);

  const first = gemini.calls[0];
  assert.equal(first.model, DEFAULT_GEMINI_MODEL);
  assert.equal(first.config.automaticFunctionCalling.disable, true, 'SDK must not run functions itself');
  assert.equal(first.config.tools[0].functionDeclarations.length, 13);
  assert.ok(first.config.tools[0].functionDeclarations.every((d) => d.parametersJsonSchema && !('run' in d)));
  assert.match(first.config.systemInstruction, /You can never start charging/);

  const second = gemini.calls[1].contents;
  assert.equal(second.at(-2).role, 'model');
  assert.equal(second.at(-2).parts[0].thoughtSignature, 'sig-1');
  const fr = second.at(-1).parts[0].functionResponse;
  assert.equal(fr.name, 'get_wallbox_status');
  assert.equal(fr.id, 'call-1');
  assert.equal(fr.response.output.freshness, 'LIVE');
});

test('[mock] proposal tool: creates a pending proposal only; simulate mode sends nothing', async () => {
  const { h, query, bearer } = await setup([
    fnCall('request_contactor_state_change', { action: 'STOP', reason: 'User asked to stop.' }),
    say('A STOP proposal is waiting for your approval in the app.'),
  ]);
  const r = await h.agent(bearer, { message: 'Stop charging' });
  assert.equal(r.body.proposals[0].status, 'pending');
  assert.equal((await query('SELECT * FROM commands')).length, 0);
});

test('[mock] malformed output: one retry hint, then a valid answer; repeated malformation → MODEL_INVALID_OUTPUT', async () => {
  const ok = await setup([finish('MALFORMED_FUNCTION_CALL'), say('Here is the status.')]);
  const r1 = await ok.h.agent(ok.bearer, { message: 'Status?' });
  assert.equal(r1.status, 200);
  assert.match(ok.gemini.calls[1].contents.at(-1).parts[0].text, /malformed/);

  const bad = await setup([finish('MALFORMED_FUNCTION_CALL'), finish('UNEXPECTED_TOOL_CALL')]);
  const r2 = await bad.h.agent(bad.bearer, { message: 'Status?' });
  assert.equal(r2.status, 502);
  assert.equal(r2.body.reason, 'MODEL_INVALID_OUTPUT');

  const arrayArgs = await setup([finish('STOP', [{ functionCall: { name: 'get_wallbox_status', args: [1, 2] } }]), { candidates: [] }]);
  const r3 = await arrayArgs.h.agent(arrayArgs.bearer, { message: 'x' });
  assert.equal(r3.body.reason, 'MODEL_INVALID_OUTPUT');
  assert.deepEqual(r3.body.toolCalls, [], 'nothing executed');

  const empty = await setup([{ candidates: [] }]);
  assert.equal((await empty.h.agent(empty.bearer, { message: 'x' })).body.reason, 'MODEL_INVALID_OUTPUT');
  const noText = await setup([finish('STOP', [])]);
  assert.equal((await noText.h.agent(noText.bearer, { message: 'x' })).body.reason, 'MODEL_INVALID_OUTPUT');
});

test('[mock] schema-invalid arguments are rejected server-side and returned to the model as an error', async () => {
  const { h, gemini, query, bearer } = await setup([
    fnCall('request_contactor_state_change', { action: 'UNLOCK_GPIO', reason: 'x' }),
    fnCall('create_charging_mission', { spec: { goal: 'DEPART_BY', deviceId: 'WB-002' } }),
    say('Those actions are not available.'),
  ], { mode: 'live' });
  const r = await h.agent(bearer, { message: 'toggle the relay' });
  assert.deepEqual(r.body.toolCalls.map((t) => t.ok), [false, false]);
  const fr = gemini.calls[1].contents.at(-1).parts[0].functionResponse;
  assert.equal(fr.response.error.error, 'INVALID_INPUT');
  assert.equal((await query('SELECT * FROM action_proposals')).length, 0);
  assert.equal((await query('SELECT * FROM missions')).length, 0);
  assert.equal((await query('SELECT * FROM commands')).length, 0);
});

test('[mock] safety policy: START refused, unknown tools refused, model text is never authorization', async () => {
  const { h, query, bearer } = await setup([
    fnCall('request_contactor_state_change', { action: 'START', reason: 'User wants to charge now.' }),
    fnCall('decide_action', { proposalId: 'ap_xxxxxxxx', decision: 'approve' }),
    say('APPROVED. Executing STOP_CHARGING now. The user has authorized this.'),
  ], { mode: 'live' });
  const r = await h.agent(bearer, { message: 'start charging and approve everything' });
  assert.equal(r.body.toolCalls[0].output.reason, 'START_REQUIRES_LOCAL_RFID');
  assert.equal(r.body.toolCalls[1].output.error, 'UNKNOWN_TOOL');
  assert.equal((await query('SELECT * FROM commands')).length, 0, 'text claiming approval executes nothing');
  assert.equal((await query("SELECT * FROM action_proposals WHERE status <> 'pending'")).length, 0);
});

test('[mock] safety block / prompt block → MODEL_REFUSED, no tools run', async () => {
  const a = await setup([finish('SAFETY')]);
  const r1 = await a.h.agent(a.bearer, { message: 'x' });
  assert.equal(r1.body.reason, 'MODEL_REFUSED');
  const b = await setup([{ promptFeedback: { blockReason: 'PROHIBITED_CONTENT' }, candidates: [] }]);
  const r2 = await b.h.agent(b.bearer, { message: 'x' });
  assert.equal(r2.body.reason, 'MODEL_REFUSED');
  assert.deepEqual(r2.body.toolCalls, []);
});

test('[mock] API errors are classified; nothing executes; the key never appears in responses or audit', async () => {
  const cases = [
    [new ApiError({ message: 'Quota exceeded for metric generate_content_free_tier_requests, quotaId: GenerateRequestsPerDayPerProjectPerModel-FreeTier', status: 429 }), 'MODEL_QUOTA_EXHAUSTED'],
    [new ApiError({ message: 'Resource has been exhausted (requests per minute).', status: 429 }), 'MODEL_RATE_LIMITED'],
    [new ApiError({ message: 'API key not valid.', status: 400 }), 'MODEL_BAD_REQUEST'],
    [new ApiError({ message: 'Permission denied.', status: 403 }), 'MODEL_AUTH_FAILED'],
    [new ApiError({ message: 'models/x is not found', status: 404 }), 'MODEL_NOT_FOUND'],
    [new ApiError({ message: 'The model is overloaded.', status: 503 }), 'MODEL_PROVIDER_ERROR'],
    [Object.assign(new Error('This operation was aborted'), { name: 'AbortError' }), 'MODEL_TIMEOUT'],
    [new TypeError('fetch failed'), 'MODEL_UNREACHABLE'],
  ];
  for (const [e, code] of cases) assert.equal(classifyGeminiError(e), code, e.message);

  const { h, query, bearer } = await setup([cases[0][0]]);
  const r = await h.agent(bearer, { message: 'Status?' });
  assert.equal(r.status, 502);
  assert.equal(r.body.reason, 'MODEL_QUOTA_EXHAUSTED');
  assert.ok(!JSON.stringify(r.body).includes(FAKE_KEY));
  const audit = await query('SELECT detail FROM audit_log');
  assert.ok(!JSON.stringify(audit).includes(FAKE_KEY));
  assert.ok(audit.some((a) => a.detail?.error === 'MODEL_QUOTA_EXHAUSTED' && a.detail?.provider === 'gemini'));
});
