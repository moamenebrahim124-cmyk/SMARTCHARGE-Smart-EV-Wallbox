// Anthropic (Claude) adapter for the agent loop — the original provider,
// kept selectable with AGENT_PROVIDER=anthropic.
import Anthropic from '@anthropic-ai/sdk';

export const DEFAULT_ANTHROPIC_MODEL = 'claude-opus-5-5';
export const REQUEST_TIMEOUT_MS = 30000;

/**
 * @param {{beta:{messages:{create:Function}}}} [client]  injected in tests
 */
export function createAnthropicAdapter({ apiKey, model = DEFAULT_ANTHROPIC_MODEL, client = null }) {
  const c = client ?? (apiKey ? new Anthropic({ apiKey, maxRetries: 2, timeout: REQUEST_TIMEOUT_MS }) : null);

  return {
    provider: 'anthropic',
    model,
    available: Boolean(c),

    start(system, tools, history, userText) {
      return {
        system,
        tools: tools.map(({ name, description, input_schema }) => ({ name, description, input_schema })),
        messages: [...history.map((h) => ({ role: h.role, content: h.content })), { role: 'user', content: userText }],
      };
    },

    async call(conv) {
      let res;
      try {
        res = await c.beta.messages.create({
          model,
          max_tokens: 4096,
          thinking: { type: 'adaptive' },
          output_config: { effort: 'medium' },
          betas: ['server-side-fallback-2026-07-01'],
          fallbacks: 'default',
          system: [{ type: 'text', text: conv.system, cache_control: { type: 'ephemeral' } }],
          tools: conv.tools,
          messages: conv.messages,
        }, { timeout: REQUEST_TIMEOUT_MS });
      } catch (e) {
        throw Object.assign(new Error(classifyAnthropicError(e)), { code: classifyAnthropicError(e), cause: e });
      }
      const content = Array.isArray(res?.content) ? res.content : [];
      const texts = content.filter((b) => b.type === 'text' && b.text.trim()).map((b) => b.text.trim());
      const calls = content.filter((b) => b.type === 'tool_use').map((b) => ({ id: b.id, providerId: b.id, name: b.name, input: b.input }));
      const stop = {
        refusal: 'REFUSAL', pause_turn: 'PAUSE', max_tokens: 'MAX_TOKENS',
      }[res?.stop_reason] ?? (res?.stop_reason === 'tool_use' && calls.length ? 'TOOL' : 'END');
      return { texts, calls, stop, raw: content };
    },

    appendResults(conv, turn, results) {
      conv.messages.push({ role: 'assistant', content: turn.raw });
      conv.messages.push({
        role: 'user',
        content: results.map((r) => ({ type: 'tool_result', tool_use_id: r.id, content: JSON.stringify(r.output).slice(0, 20000), is_error: !r.ok })),
      });
    },

    /** Structured JSON output via output_config.format; the caller validates the result. */
    async extractJson({ system, prompt, schema }) {
      try {
        const res = await c.beta.messages.create({
          model,
          max_tokens: 2048,
          output_config: { effort: 'low', format: { type: 'json_schema', schema } },
          system,
          messages: [{ role: 'user', content: prompt }],
        }, { timeout: REQUEST_TIMEOUT_MS });
        if (res?.stop_reason === 'refusal') return { ok: false, code: 'MODEL_REFUSED' };
        const text = (res?.content ?? []).filter((b) => b.type === 'text').map((b) => b.text).join('');
        const value = JSON.parse(text);
        return value && typeof value === 'object' && !Array.isArray(value) ? { ok: true, value } : { ok: false, code: 'MODEL_INVALID_OUTPUT' };
      } catch (e) {
        return { ok: false, code: e instanceof SyntaxError ? 'MODEL_INVALID_OUTPUT' : classifyAnthropicError(e) };
      }
    },

    async generateText({ system, prompt }) {
      try {
        const res = await c.beta.messages.create({
          model, max_tokens: 2048, output_config: { effort: 'low' }, system, messages: [{ role: 'user', content: prompt }],
        }, { timeout: REQUEST_TIMEOUT_MS });
        if (res?.stop_reason === 'refusal') return { ok: false, code: 'MODEL_REFUSED' };
        const text = (res?.content ?? []).filter((b) => b.type === 'text').map((b) => b.text).join('').trim();
        return text ? { ok: true, text } : { ok: false, code: 'MODEL_INVALID_OUTPUT' };
      } catch (e) {
        return { ok: false, code: classifyAnthropicError(e) };
      }
    },

    /** Server-side tool hit its iteration limit: resend to continue. */
    appendPause(conv, turn) {
      conv.messages.push({ role: 'assistant', content: turn.raw });
    },
  };
}

function classifyAnthropicError(e) {
  if (e instanceof Anthropic.RateLimitError) return 'MODEL_RATE_LIMITED';
  if (e instanceof Anthropic.APIConnectionTimeoutError) return 'MODEL_TIMEOUT';
  if (e instanceof Anthropic.APIConnectionError) return 'MODEL_UNREACHABLE';
  if (e instanceof Anthropic.AuthenticationError) return 'MODEL_AUTH_FAILED';
  return 'MODEL_PROVIDER_ERROR';
}
