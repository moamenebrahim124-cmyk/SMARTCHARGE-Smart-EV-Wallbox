// REAL Gemini integration check — opt-in, never part of `npm test`.
//
//   GEMINI_API_KEY=... npm run test:gemini-live      (optional: GEMINI_MODEL=...)
//
// What it does
// 1. One plain generateContent call to confirm the key, model and quota work.
// 2. One full agent run (real model, real tool loop) against an IN-MEMORY
//    database (pg-mem) holding a fake, SIMULATED wallbox. No Neon database, no
//    device, no cloud relay: nothing here can reach or control a wallbox.
//    AGENT_ACTIONS_MODE is forced to 'simulate' and the check fails if any
//    command was queued.
// The key is read from the environment only and is redacted from all output.
import { readFileSync } from 'node:fs';
import { GoogleGenAI } from '@google/genai';
import { newDb } from 'pg-mem';

import { createAgentRunner } from '../lib/agent/agent.js';
import { classifyGeminiError, DEFAULT_GEMINI_MODEL } from '../lib/agent/gemini.js';
import { createApi } from '../lib/core.js';
import { createMissionControl } from '../lib/mission_control.js';
import { frame } from './fixtures.js';

const KEY = process.env.GEMINI_API_KEY || '';
const MODEL = process.env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL;
const redact = (s) => (KEY ? String(s).split(KEY).join('[REDACTED]') : String(s));
const log = (...a) => console.log(redact(a.join(' ')));
const fail = (msg, code = 1) => {
  console.error(redact(`FAIL: ${msg}`));
  process.exit(code);
};

if (!KEY) fail('GEMINI_API_KEY is not set — nothing was called.', 2);
log(`Model: ${MODEL}`);

// 1. Plain call.
try {
  const ai = new GoogleGenAI({ apiKey: KEY, httpOptions: { timeout: 30000 } });
  const r = await ai.models.generateContent({ model: MODEL, contents: 'Reply with exactly: OK', config: { maxOutputTokens: 20 } });
  const text = (r.candidates?.[0]?.content?.parts ?? []).map((p) => p.text ?? '').join('').trim();
  log(`[1/2] Plain call succeeded. finishReason=${r.candidates?.[0]?.finishReason} text=${JSON.stringify(text.slice(0, 40))}`
    + ` tokens(in/out)=${r.usageMetadata?.promptTokenCount}/${r.usageMetadata?.candidatesTokenCount}`);
} catch (e) {
  fail(`plain call: ${classifyGeminiError(e)} (HTTP ${e?.status ?? '—'}) ${e?.message?.slice(0, 300) ?? ''}`);
}

// 2. Agent run on an in-memory, simulated wallbox.
const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');
const MIGRATION = readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8');
const db = newDb();
db.public.none(SCHEMA);
db.public.none(MIGRATION);
const { Pool } = db.adapters.createPg();
const pool = new Pool();
const query = async (text, params) => (await pool.query(text, params)).rows;
const env = { REGISTRATION_KEY: 'live-check-only', AGENT_ACTIONS_MODE: 'simulate', GEMINI_API_KEY: KEY, GEMINI_MODEL: MODEL };
let mc = null;
const api = createApi({ query, env, onDeviceSync: (id, t, at) => mc.service.onDeviceSync(id, t, at) });
mc = createMissionControl({ query, env, authApp: api.authApp, agentRunner: createAgentRunner({ env, query }) });
const SECRET = 'c'.repeat(64);
await api.registerDevice('live-check-only', { deviceId: 'WB-SIM', secret: SECRET });
await api.devicePairCode(`Device WB-SIM:${SECRET}`, { code: '24681357' });
const bearer = `Bearer ${(await api.appPair('127.0.0.1', { code: '24681357' })).body.token}`;
const sim = frame();
sim.device = { ...sim.device, id: 'WB-SIM', source: 'SIMULATED', hw: { measurement: 'SIMULATED', contactor: 'SIMULATED', relay: 'DISABLED' } };
sim.ts = Math.floor(Date.now() / 1000);
await api.deviceSync(`Device WB-SIM:${SECRET}`, { telemetry: sim });

const t0 = Date.now();
const r = await mc.handlers.agent(bearer, {
  message: 'What is the current wallbox status and where do the measurements come from? Do not request any actions.',
  tzOffsetMin: -new Date().getTimezoneOffset(),
});
const commands = await query('SELECT * FROM commands');
const proposals = await query('SELECT * FROM action_proposals');
log(`[2/2] Agent run: HTTP ${r.status}, ${Date.now() - t0} ms, tools=${JSON.stringify((r.body.toolCalls ?? []).map((t) => `${t.name}:${t.ok ? 'ok' : 'fail'}`))}`);
if (r.status !== 200) fail(`agent run: ${r.body.reason}`);
log(`Reply: ${r.body.reply.slice(0, 600)}`);
if (commands.length) fail('a command was queued — this must never happen in the live check');
if (!(r.body.toolCalls ?? []).some((t) => t.ok)) fail('the model answered without using any tool');
log(`Safety: commands queued=${commands.length}, proposals=${proposals.length} (simulate mode, in-memory DB).`);

// 3. Planner: real structured JSON extraction (EN + AR) + grounded explanation.
for (const message of ['I want my car to reach 80% battery charge before 7:00 AM. It is at 35% and the battery is 60 kWh.',
  'أريد الوصول إلى ٨٠٪ قبل الساعة ٧ صباحًا. البطارية الآن ٣٥٪ وسعتها ٦٠ كيلوواط ساعة.']) {
  const p = await mc.handlers.plannerPlan(bearer, { message, goal: { asked: ['departure'] }, tzOffsetMin: -new Date().getTimezoneOffset() });
  if (p.status !== 200 || p.body.ai.status !== 'ok') fail(`planner extraction: ${p.body.ai?.code ?? p.body.reason}`);
  const g = p.body.goal;
  log(`[3] Planner (${g.language}): goal target=${g.targetSocPct} current=${g.currentSocPct} cap=${g.batteryCapacityKwh} departure=${g.departureLabel ?? '—'}`
    + ` questions=${JSON.stringify(p.body.questions.map((q) => q.field))} scenarios=${JSON.stringify(p.body.plan?.scenarios.map((s) => `${s.id}:${s.feasible}`) ?? [])}`
    + ` explanation=${p.body.explanation?.source ?? '—'}${p.body.explanation?.aiRejected ? ` (rejected: ${p.body.explanation.aiRejected})` : ''}`);
}
if ((await query('SELECT * FROM commands')).length) fail('a command was queued');
log('PASS: real Gemini call, tool loop and planner extraction succeeded.');
