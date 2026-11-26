// Google Gemini adapter for the agent loop (official SDK: @google/genai).
//
// The adapter only translates between the provider-neutral loop in agent.js
// and the Gemini API. It never executes anything: function calls are handed
// to the loop, which validates them against the tool schemas before running.
//
// Structured output: the model acts only through declared functions (JSON
// arguments, validated server-side). Its text is display text only and is
// never parsed for commands or treated as authorization.
import { ApiError, GoogleGenAI } from '@google/genai';

// Newest stable (non-preview) Flash-Lite model listed by models.list for the
// project on 2026-10-25; override with GEMINI_MODEL.
export const DEFAULT_GEMINI_MODEL = 'gemini-3.5-flash-lite';
export const GEMINI_TIMEOUT_MS = 30000;

const BLOCKED = new Set(['SAFETY', 'PROHIBITED_CONTENT', 'BLOCKLIST', 'SPII', 'RECITATION', 'IMAGE_SAFETY']);
const MALFORMED = new Set(['MALFORMED_FUNCTION_CALL', 'UNEXPECTED_TOOL_CALL']);

/**
 * @param {{models:{generateContent:Function}}} [client]  injected in tests
 */
export function createGeminiAdapter({ apiKey, model = DEFAULT_GEMINI_MODEL, client = null }) {
  const ai = client ?? (apiKey
    ? new GoogleGenAI({ apiKey, httpOptions: { timeout: GEMINI_TIMEOUT_MS, retryOptions: { attempts: 2 } } })
    : null);

  return {
    provider: 'gemini',
    model,
    available: Boolean(ai),

    start(system, tools, history, userText) {
      return {
        system,
        declarations: tools.map(({ name, description, input_schema }) => ({ name, description, parametersJsonSchema: input_schema })),
        contents: [
          ...history.map((h) => ({ role: h.role === 'assistant' ? 'model' : 'user', parts: [{ text: h.content }] })),
          { role: 'user', parts: [{ text: userText }] },
        ],
        synthetic: 0,
      };
    },

    /** One model turn → normalized {texts, calls, stop}. Throws classified errors. */
    async call(conv) {
      let res;
      try {
        res = await ai.models.generateContent({
          model,
          contents: conv.contents,
          config: {
            systemInstruction: conv.system,
            tools: [{ functionDeclarations: conv.declarations }],
            toolConfig: { functionCallingConfig: { mode: 'AUTO' } },
            automaticFunctionCalling: { disable: true },
            maxOutputTokens: 2048,
          },
        });
      } catch (e) {
        throw tag(classifyGeminiError(e), e);
      }
      return normalize(res, conv);
    },

    appendResults(conv, turn, results) {
      // The model's content goes back verbatim (keeps thought signatures intact).
      if (turn.raw) conv.contents.push(turn.raw);
      conv.contents.push({
        role: 'user',
        parts: results.map((r) => ({
          functionResponse: {
            name: r.name,
            ...(r.providerId ? { id: r.providerId } : {}),
            response: r.ok ? { output: r.output } : { error: r.output },
          },
        })),
      });
    },

    /**
     * Structured JSON output (no tools). The schema constrains generation; the
     * caller still validates the parsed object — model output is untrusted.
     * Resolves {ok:true, value} | {ok:false, code}.
     */
    async extractJson({ system, prompt, schema }) {
      let res;
      try {
        res = await ai.models.generateContent({
          model,
          contents: [{ role: 'user', parts: [{ text: prompt }] }],
          config: { systemInstruction: system, responseMimeType: 'application/json', responseJsonSchema: schema, maxOutputTokens: 1024 },
        });
      } catch (e) {
        return { ok: false, code: classifyGeminiError(e) };
      }
      if (res?.promptFeedback?.blockReason) return { ok: false, code: 'MODEL_REFUSED' };
      const cand = res?.candidates?.[0];
      if (!cand || BLOCKED.has(cand.finishReason)) return { ok: false, code: cand ? 'MODEL_REFUSED' : 'MODEL_INVALID_OUTPUT' };
      const text = (cand.content?.parts ?? []).filter((p) => typeof p?.text === 'string' && !p.thought).map((p) => p.text).join('');
      try {
        const value = JSON.parse(text);
        if (!value || typeof value !== 'object' || Array.isArray(value)) return { ok: false, code: 'MODEL_INVALID_OUTPUT' };
        return { ok: true, value };
      } catch {
        return { ok: false, code: 'MODEL_INVALID_OUTPUT' };
      }
    },

    /** Plain-text generation (explanations). Resolves {ok:true, text} | {ok:false, code}. */
    async generateText({ system, prompt }) {
      try {
        const res = await ai.models.generateContent({
          model,
          contents: [{ role: 'user', parts: [{ text: prompt }] }],
          config: { systemInstruction: system, maxOutputTokens: 1024 },
        });
        const cand = res?.candidates?.[0];
        if (res?.promptFeedback?.blockReason || BLOCKED.has(cand?.finishReason)) return { ok: false, code: 'MODEL_REFUSED' };
        const text = (cand?.content?.parts ?? []).filter((p) => typeof p?.text === 'string' && !p.thought).map((p) => p.text).join('').trim();
        return text ? { ok: true, text } : { ok: false, code: 'MODEL_INVALID_OUTPUT' };
      } catch (e) {
        return { ok: false, code: classifyGeminiError(e) };
      }
    },

    /** After a malformed function call: ask once more for a valid call or a text answer. */
    appendRetryHint(conv, turn) {
      if (turn.raw) conv.contents.push(turn.raw);
      conv.contents.push({
        role: 'user',
        parts: [{ text: 'Your last function call was malformed. Call one of the declared functions with valid JSON arguments, or answer in text.' }],
      });
    },
  };
}

function normalize(res, conv) {
  const block = res?.promptFeedback?.blockReason;
  if (block) return { texts: [], calls: [], stop: 'REFUSAL', raw: null };
  const cand = Array.isArray(res?.candidates) ? res.candidates[0] : null;
  if (!cand) return { texts: [], calls: [], stop: 'INVALID_OUTPUT', raw: null };
  const reason = cand.finishReason ?? 'STOP';
  if (BLOCKED.has(reason)) return { texts: [], calls: [], stop: 'REFUSAL', raw: null };
  const parts = Array.isArray(cand.content?.parts) ? cand.content.parts : [];
  const texts = [];
  const calls = [];
  let malformed = MALFORMED.has(reason);
  for (const p of parts) {
    if (!p || typeof p !== 'object') { malformed = true; continue; }
    if (typeof p.text === 'string' && !p.thought && p.text.trim()) texts.push(p.text.trim());
    if (p.functionCall) {
      const fc = p.functionCall;
      const args = fc.args ?? {};
      if (typeof fc.name !== 'string' || !fc.name || typeof args !== 'object' || Array.isArray(args)) { malformed = true; continue; }
      calls.push({ id: fc.id ?? `gemini-call-${++conv.synthetic}`, providerId: fc.id ?? null, name: fc.name, input: args });
    }
  }
  const raw = cand.content && Array.isArray(cand.content.parts) ? { role: 'model', parts: cand.content.parts } : null;
  if (malformed && !calls.length) return { texts, calls: [], stop: 'MALFORMED', raw };
  if (calls.length) return { texts, calls, stop: 'TOOL', raw };
  if (reason === 'MAX_TOKENS') return { texts, calls: [], stop: 'MAX_TOKENS', raw };
  if (!texts.length) return { texts, calls: [], stop: 'INVALID_OUTPUT', raw };
  return { texts, calls: [], stop: 'END', raw };
}

const tag = (code, cause) => Object.assign(new Error(code), { code, cause });

/** Maps SDK / network failures to stable reason codes (no secrets, no raw messages to clients). */
export function classifyGeminiError(e) {
  const status = e instanceof ApiError || typeof e?.status === 'number' ? e.status : null;
  const msg = String(e?.message ?? '');
  if (status === 429) {
    // Daily quota (or a 0 limit = no quota for this model) vs a per-minute burst.
    return /PerDay|per day|limit: ?0\b/i.test(msg) ? 'MODEL_QUOTA_EXHAUSTED' : 'MODEL_RATE_LIMITED';
  }
  if (status === 401 || status === 403) return 'MODEL_AUTH_FAILED';
  if (status === 404) return 'MODEL_NOT_FOUND';
  if (status === 400) return 'MODEL_BAD_REQUEST';
  if (status !== null && status >= 500) return 'MODEL_PROVIDER_ERROR';
  if (e?.name === 'AbortError' || e?.name === 'TimeoutError' || /timed? ?out|aborted/i.test(msg)) return 'MODEL_TIMEOUT';
  if (/fetch failed|ENOTFOUND|ECONNREFUSED|ECONNRESET|EAI_AGAIN|network/i.test(msg + String(e?.cause?.code ?? ''))) return 'MODEL_UNREACHABLE';
  return 'MODEL_PROVIDER_ERROR';
}
