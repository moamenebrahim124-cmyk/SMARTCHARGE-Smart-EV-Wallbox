// Tool-using charging agent. Provider-neutral loop; the model is reached via an
// adapter (Gemini — default when GEMINI_API_KEY is set — or Anthropic).
//
// The model plans and explains; the backend validates every tool input and
// owns every decision with a physical effect (proposal → user approval →
// backend checks → ESP32 checks). The model's text is never parsed for
// actions and never counts as authorization.
import { createAnthropicAdapter, DEFAULT_ANTHROPIC_MODEL } from './anthropic.js';
import { createGeminiAdapter, DEFAULT_GEMINI_MODEL } from './gemini.js';
import { annotateReply } from './evidence.js';
import { buildTools, executeTool } from './tools.js';

export const DEFAULT_MODEL = DEFAULT_ANTHROPIC_MODEL;
export const MAX_ITERATIONS = 8;
export const RUN_DEADLINE_MS = 75000;
export const MAX_RUNS_PER_HOUR = 30;
export const MAX_MALFORMED_RETRIES = 1;

export const SYSTEM_PROMPT = `You are the charging agent of the SmartCharge ESP32 EV wallbox (Mission Control).

What this hardware is:
- A single AC outlet switched by a contactor whose coil is driven by a relay on the ESP32. No control pilot: it cannot read the vehicle battery, state of charge, capacity or range, and it cannot set the charging current — only switch on/off.
- Charging can only be STARTED by an RFID tap at the wallbox. You can never start charging.
- Electrical values carry provenance: REAL, UNVERIFIED (current channel not calibrated), SIMULATED (simulated meter) or UNKNOWN. Freshness: LIVE, STALE, OFFLINE, UNKNOWN.

Rules:
- Use tools to get facts. Never state a reading, price, battery %, range, status, history event or command result that a tool did not return in this conversation.
- If data is missing, say exactly what is missing and ask the user; do not guess. Battery %, capacity, departure time, tariff and vehicle power must come from the user or the profile.
- Always say when a number is SIMULATED, an ESTIMATE, UNVERIFIED or STALE. Label Digital Twin results as simulations.
- Do not call a plan optimal; use the recommendation objective the simulation states.
- For a charging goal, call create_charging_mission (the user approves it in the app). Use compare_charging_strategies to explain trade-offs.
- For stop/pause, call request_contactor_state_change. It only creates a proposal; tell the user it needs their approval in the app and may be blocked by safety checks. Never claim it was executed.
- You can never start or resume charging, and never energize the relay/contactor. To resume, the user presses RESUME in the app; to start, they tap their RFID card at the wallbox.
- Diagnosis: use diagnose_fault and report each finding's classification. Never declare a sensor, contactor or protection circuit healthy from software data.
- Safety first: if anything is uncertain, recommend the conservative action (stop / inspect) and never suggest bypassing RFID, interlocks or ESP32 limits.
- Be concise. Use short paragraphs or bullets. Times are local to the user.`;

/** Picks the model adapter from the server environment (keys never leave the server). */
export function createModelAdapter({ env = {}, client = null, geminiClient = null }) {
  const provider = env.AGENT_PROVIDER || (env.GEMINI_API_KEY || geminiClient ? 'gemini' : 'anthropic');
  if (provider === 'gemini') {
    return createGeminiAdapter({ apiKey: env.GEMINI_API_KEY, model: env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL, client: geminiClient });
  }
  return createAnthropicAdapter({ apiKey: env.ANTHROPIC_API_KEY, model: env.AGENT_MODEL || DEFAULT_ANTHROPIC_MODEL, client });
}

/**
 * @param {object} deps
 * @param {object} [deps.client]        Anthropic client (tests)
 * @param {object} [deps.geminiClient]  Gemini client (tests)
 * @param {object} deps.env
 * @param {() => number} [deps.now]
 * @param {(q:string,p:any[])=>Promise<any[]>} deps.query
 */
export function createAgentRunner({ client = null, geminiClient = null, env = {}, now = () => Date.now(), query }) {
  const adapter = createModelAdapter({ env, client, geminiClient });
  const tools = buildTools();
  const maxRuns = Number(env.AGENT_MAX_RUNS_PER_HOUR) || MAX_RUNS_PER_HOUR;

  async function run(service, deviceId, body) {
    const message = typeof body.message === 'string' ? body.message.trim() : '';
    if (!message || message.length > 2000) return { status: 400, body: { ok: false, reason: 'BAD_MESSAGE' } };
    const tz = Number.isInteger(body.tzOffsetMin) && Math.abs(body.tzOffsetMin) <= 840 ? body.tzOffsetMin : null;

    const t0 = now();
    const recent = await query(
      "SELECT count(*)::int AS n FROM audit_log WHERE device_id = $1 AND action = 'agent_run' AND at > $2",
      [deviceId, new Date(t0 - 3600000).toISOString()],
    );
    if ((recent[0]?.n ?? 0) >= maxRuns) return { status: 429, body: { ok: false, reason: 'RATE_LIMITED' } };

    // Prior turns: plain text only, last 6, starting with the user — never tool results from the client.
    const history = (Array.isArray(body.history) ? body.history : [])
      .filter((h) => (h?.role === 'user' || h?.role === 'assistant') && typeof h.text === 'string' && h.text.length <= 4000)
      .slice(-6)
      .map((h) => ({ role: h.role, content: h.text }));
    while (history.length && history[0].role !== 'user') history.shift();
    const localNow = tz === null ? 'unknown time zone' : new Date(t0 + tz * 60000).toISOString().slice(0, 16).replace('T', ' ');
    const conv = adapter.start(SYSTEM_PROMPT, tools, history, `[Local time now: ${localNow}]\n${message}`);

    const toolCalls = [];
    const texts = [];
    let stopReason = null;
    let error = null;
    let malformed = 0;
    for (let i = 0; i < MAX_ITERATIONS; i++) {
      if (now() - t0 > RUN_DEADLINE_MS) { error = 'RUN_DEADLINE_EXCEEDED'; break; }
      let turn;
      try {
        turn = await adapter.call(conv);
      } catch (e) {
        error = e.code || 'MODEL_PROVIDER_ERROR';
        break;
      }
      stopReason = turn.stop;
      texts.push(...turn.texts);
      if (turn.stop === 'REFUSAL') { error = 'MODEL_REFUSED'; break; }
      if (turn.stop === 'PAUSE') { adapter.appendPause(conv, turn); continue; }
      if (turn.stop === 'MALFORMED') {
        if (malformed++ < MAX_MALFORMED_RETRIES && adapter.appendRetryHint) { adapter.appendRetryHint(conv, turn); continue; }
        error = 'MODEL_INVALID_OUTPUT';
        break;
      }
      if (turn.stop === 'INVALID_OUTPUT') { error = 'MODEL_INVALID_OUTPUT'; break; }
      if (turn.stop === 'MAX_TOKENS') { error = 'MODEL_MAX_TOKENS'; break; }
      if (turn.stop !== 'TOOL') break;
      const results = [];
      for (const c of turn.calls) {
        const r = await executeTool(tools, service, deviceId, c.name, c.input);
        toolCalls.push({ name: c.name, kind: tools.find((t) => t.name === c.name)?.kind ?? 'UNKNOWN', input: c.input, ok: r.ok, output: r.output });
        results.push({ id: c.id, providerId: c.providerId, name: c.name, ok: r.ok, output: r.output });
      }
      adapter.appendResults(conv, turn, results);
      if (i === MAX_ITERATIONS - 1) error = 'MAX_ITERATIONS';
    }

    const proposals = toolCalls.filter((t) => t.name === 'request_contactor_state_change' && t.ok).map((t) => t.output.proposal);
    const missions = toolCalls.filter((t) => t.name === 'create_charging_mission' && t.ok).map((t) => t.output.mission);
    await service.audit(deviceId, 'agent', 'agent_run', error ? 'error' : 'ok', {
      provider: adapter.provider, model: adapter.model, stopReason, error,
      tools: toolCalls.map((t) => `${t.name}:${t.ok ? 'ok' : 'fail'}`), ms: now() - t0,
    });
    if (error && !texts.length) {
      return { status: 502, body: { ok: false, reason: error, toolCalls, proposals, missions } };
    }
    // Deterministic post-processing (never parsed for actions): where the data
    // came from, and a correction for battery-% claims the user did not make.
    const userTexts = [message, ...history.filter((h) => h.role === 'user').map((h) => h.content)];
    const annotated = annotateReply({ reply: texts.join('\n\n'), toolCalls, userTexts });
    if (annotated.claimGuard.socClaimsFlagged.length) {
      await service.audit(deviceId, 'agent', 'claim_guard', 'flagged', { socClaimsFlagged: annotated.claimGuard.socClaimsFlagged });
    }
    return {
      status: 200,
      body: {
        ok: true, reply: annotated.reply, evidence: annotated.evidence, claimGuard: annotated.claimGuard,
        advisoryOnly: true, incomplete: error, toolCalls, proposals, missions, provider: adapter.provider, model: adapter.model,
      },
    };
  }

  return { available: adapter.available, run, model: adapter.model, provider: adapter.provider, adapter };
}
