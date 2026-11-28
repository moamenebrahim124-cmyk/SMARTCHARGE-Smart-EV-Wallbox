// Local development / demo server for the SmartCharge backend — NOT for production.
//
//   node scripts/local_server.mjs [--port 8787] [--fake-model] [--mode simulate|live|disabled]
//
// Same router and handlers as the Neon Function (index.mjs), but:
//   - the database is an in-memory Postgres (pg-mem) created from schema.sql + migrations
//     (everything is lost when the process exits);
//   - REGISTRATION_KEY defaults to a dev key (override with the env var);
//   - the AI model: GEMINI_API_KEY / ANTHROPIC_API_KEY from the environment if set, otherwise
//     --fake-model gives a deterministic, scripted stand-in (no network) so the whole AI path
//     (tool calls, evidence, claim guard, proposals) can be demonstrated offline.
//     Without a key and without --fake-model the agent answers AI_UNAVAILABLE (as in production).
// Listens on 127.0.0.1 only. The Flutter app accepts http:// only for localhost.
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { newDb } from 'pg-mem';

import { createAgentRunner } from '../lib/agent/agent.js';
import { createApi } from '../lib/core.js';
import { createMissionControl } from '../lib/mission_control.js';
import { createHandler } from '../lib/router.js';

export const DEV_REGISTRATION_KEY = 'local-dev-registration-key-0123456789';

/**
 * Deterministic stand-in for the Gemini client (same interface as @google/genai's
 * models.generateContent). It decides from the user's words which tool to call, then
 * answers ONLY with numbers taken from the tool results it received.
 */
export function createFakeGemini() {
  const lastUserText = (contents) => {
    for (let i = contents.length - 1; i >= 0; i--) {
      const t = contents[i].parts?.find((p) => typeof p.text === 'string');
      if (contents[i].role === 'user' && t) return t.text.toLowerCase();
    }
    return '';
  };
  const toolResults = (contents) =>
    contents.flatMap((c) => (c.parts || []).filter((p) => p.functionResponse).map((p) => p.functionResponse));
  const call = (name, args = {}) => ({
    candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ functionCall: { name, args } }] } }],
  });
  const say = (text) => ({ candidates: [{ finishReason: 'STOP', content: { role: 'model', parts: [{ text }] } }] });
  return {
    models: {
      generateContent: async ({ contents }) => {
        const q = lastUserText(contents);
        const done = toolResults(contents);
        const has = (n) => done.some((r) => r.name === n);
        if (/\b(stop|pause|resume)\b/.test(q) && !has('request_contactor_state_change')) {
          const action = q.includes('resume') ? 'RESUME' : q.includes('pause') ? 'PAUSE' : 'STOP';
          return call('request_contactor_state_change', { action, reason: `user asked to ${action.toLowerCase()}` });
        }
        if (/\b(how long|plan|kwh|cost)\b/.test(q) && !has('compare_charging_strategies')) {
          return call('compare_charging_strategies', { spec: { goal: 'ESTIMATE', targetEnergyKwh: 10 } });
        }
        if (!has('get_wallbox_status')) return call('get_wallbox_status');
        const st = done.find((r) => r.name === 'get_wallbox_status')?.response?.output ?? {};
        const m = st.measurements ?? {};
        const req = done.find((r) => r.name === 'request_contactor_state_change');
        const lines = [
          `[demo model] Wallbox state ${st.state ?? 'unknown'}, telemetry ${st.freshness ?? 'UNKNOWN'}, provenance ${st.measurementProvenance ?? 'UNKNOWN'}.`,
          `Measured: ${m.voltageV ?? '—'} V, ${m.currentA ?? '—'} A, ${m.powerW ?? '—'} W.`,
        ];
        if (req) lines.push(req.response?.output ? 'I created a proposal; approve it in the app (the wallbox checks it again).'
          : `The request was refused: ${req.response?.error?.reason ?? 'refused'}.`);
        if (has('compare_charging_strategies')) lines.push('The Digital Twin comparison above is SIMULATED.');
        return say(lines.join(' '));
      },
    },
  };
}

const SCHEMA_SQL = [readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'),
  readFileSync(new URL('../migrations/002_mission_control.sql', import.meta.url), 'utf8')];
// Tables in creation order (restore order respects references).
export const TABLES = SCHEMA_SQL.flatMap((s) => [...s.matchAll(/CREATE TABLE IF NOT EXISTS (\w+)/gi)].map((m) => m[1]));

const toParam = (v) => (v instanceof Date ? v.toISOString() : v !== null && typeof v === 'object' ? JSON.stringify(v) : v);

/** Dumps every table to a JSON file (written to .tmp, then renamed). */
export async function saveDb(query, file) {
  const out = {};
  for (const t of TABLES) out[t] = await query('SELECT * FROM ' + t);
  writeFileSync(file + '.tmp', JSON.stringify(out));
  renameSync(file + '.tmp', file);
}

/** Loads a dump written by saveDb (rows that fail to insert are counted, not fatal). */
export async function loadDb(query, file) {
  const data = JSON.parse(readFileSync(file, 'utf8'));
  let rows = 0, failed = 0;
  for (const t of TABLES) {
    for (const r of data[t] ?? []) {
      const cols = Object.keys(r);
      const marks = cols.map((_, i) => '$' + (i + 1)).join(', ');
      try {
        await query('INSERT INTO ' + t + ' (' + cols.join(', ') + ') VALUES (' + marks + ')', cols.map((c) => toParam(r[c])));
        rows++;
      } catch {
        failed++;
      }
    }
  }
  return { rows, failed };
}

export async function startLocalServer({ port = 8787, host = '127.0.0.1', fakeModel = false, mode = 'simulate', env = process.env, dataFile = null } = {}) {
  const db = newDb();
  for (const sql of SCHEMA_SQL) db.public.none(sql);
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  const query = async (text, params) => (await pool.query(text, params)).rows;
  const restored = dataFile && existsSync(dataFile) ? await loadDb(query, dataFile) : null;
  const hasKey = Boolean(env.GEMINI_API_KEY || env.ANTHROPIC_API_KEY);
  const e = {
    ...env,
    REGISTRATION_KEY: env.REGISTRATION_KEY || DEV_REGISTRATION_KEY,
    AGENT_ACTIONS_MODE: mode,
    ...(fakeModel && !hasKey ? { GEMINI_API_KEY: 'fake-model-no-network', AGENT_PROVIDER: 'gemini' } : {}),
  };
  let mc = null;
  const api = createApi({ query, env: e, onDeviceSync: (id, t, at, off) => mc.service.onDeviceSync(id, t, at, off) });
  mc = createMissionControl({
    query, env: e, authApp: api.authApp,
    agentRunner: createAgentRunner({ env: e, query, geminiClient: fakeModel && !hasKey ? createFakeGemini() : null }),
  });
  const handle = createHandler(api, mc.handlers);
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const body = Buffer.concat(chunks);
    const request = new Request(`http://127.0.0.1:${port}${req.url}`, {
      method: req.method,
      headers: { ...req.headers, 'x-forwarded-for': req.socket.remoteAddress || '127.0.0.1' },
      body: req.method === 'GET' || req.method === 'HEAD' ? undefined : body,
    });
    const r = await handle(request);
    res.writeHead(r.status, Object.fromEntries(r.headers));
    res.end(Buffer.from(await r.arrayBuffer()));
  });
  let saver = null;
  if (dataFile) saver = setInterval(() => { saveDb(query, dataFile).catch((err) => console.error('save failed:', err.message)); }, 5000);
  return new Promise((resolve) => server.listen(port, host, () => resolve({
    server, port, host, url: 'http://127.0.0.1:' + port, registrationKey: e.REGISTRATION_KEY, restored, query,
    model: fakeModel && !hasKey ? 'fake (scripted, offline)' : hasKey ? 'real (key from env)' : 'none (AI_UNAVAILABLE)',
    save: () => (dataFile ? saveDb(query, dataFile) : Promise.resolve()),
    close: async () => {
      if (saver) clearInterval(saver);
      if (dataFile) await saveDb(query, dataFile);
      await new Promise((r) => server.close(r));
    },
  })));
}

if (process.argv[1] && import.meta.url.endsWith(process.argv[1].replace(/\\/g, '/').split('/').pop())) {
  const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
  const s = await startLocalServer({
    port: Number(arg('--port', 8787)), fakeModel: process.argv.includes('--fake-model'), mode: arg('--mode', 'simulate'),
  });
  console.log(`SmartCharge local backend on ${s.url}  (in-memory DB, model: ${s.model}, actions: ${arg('--mode', 'simulate')})`);
  console.log(`registration key: ${s.registrationKey}   Ctrl+C to stop`);
}
