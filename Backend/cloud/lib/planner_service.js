// HTTP-facing planner service (device-scoped; the caller is authenticated by
// the app token in mission_control.js). See lib/planner.js for the rules.
import { validate } from './agent/schema.js';
import {
  GOAL_SCHEMA, RANGES, buildPlan, clarifications, detectLanguage, explanationFacts, explanationIsGrounded, extractGoal,
  mergeGoal, resolveDeparture, resolveInputs, summarize, EXPLAIN_SYSTEM,
} from './planner.js';

export const PLANNER_MAX_AI_CALLS_PER_HOUR = 60;
const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;

const PATCH_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  properties: {
    ...Object.fromEntries(Object.entries(RANGES).map(([k, [lo, hi]]) => [k, { type: 'number', minimum: lo, maximum: hi }])),
    departureLocal: { type: 'string', pattern: HHMM.source },
    departureDay: { type: 'string', enum: ['today', 'tomorrow', 'unspecified'] },
    noDeadline: { type: 'boolean' },
    windowStartLocal: { type: 'string', pattern: HHMM.source },
    windowEndLocal: { type: 'string', pattern: HHMM.source },
    laterStartLocal: { type: 'string', pattern: HHMM.source },
    clear: { type: 'array', maxItems: 10, items: { type: 'string', enum: ['departure', 'window', 'laterStart', 'chargingPowerKw', 'efficiencyPct'] } },
  },
};

const CONFIRM = {
  en: (f, v) => `I understood ${f} = ${v}, but couldn't find that in your message. Please type the value to confirm.`,
  ar: (f, v) => `فهمت أن ${f} = ${v} لكنني لم أجد ذلك في رسالتك. يرجى كتابة القيمة للتأكيد.`,
};

const ok = (body) => ({ status: 200, body: { ok: true, ...body } });
const err = (status, reason, extra = {}) => ({ status, body: { ok: false, reason, ...extra } });

export function createPlannerService({ service, adapter, query, now = () => Date.now() }) {
  async function context(deviceId) {
    const [assessment, profile, history] = await Promise.all([service.assess(deviceId), service.getProfile(deviceId), service.history(deviceId, 24)]);
    return { assessment, profile, history };
  }

  function tzOf(body, profile) {
    return Number.isInteger(body?.tzOffsetMin) && Math.abs(body.tzOffsetMin) <= 840 ? body.tzOffsetMin : (profile?.tzOffsetMin ?? 0);
  }

  function readGoal(raw) {
    const goal = raw && typeof raw === 'object' ? { ...raw } : {};
    const errors = validate(GOAL_SCHEMA, goal);
    return errors.length ? { errors } : { goal };
  }

  function applyPatch(goal, patch, t, tz) {
    let g = { ...goal };
    const invalid = [];
    for (const k of Object.keys(RANGES)) if (patch[k] !== undefined) g[k] = patch[k];
    for (const c of patch.clear ?? []) {
      if (c === 'departure') { delete g.departureAtMs; delete g.departureLabel; }
      if (c === 'window') { delete g.windowStartLocal; delete g.windowEndLocal; }
      if (c === 'laterStart') delete g.laterStartLocal;
      if (c === 'chargingPowerKw' || c === 'efficiencyPct') delete g[c];
    }
    if (patch.noDeadline) g = mergeGoal(g, {}, { noDeadline: true });
    if (patch.departureLocal) {
      const dep = resolveDeparture({ departureTime: patch.departureLocal, departureDay: patch.departureDay ?? 'unspecified' }, t, tz);
      if (dep.invalid) invalid.push({ field: 'departure', message: dep.invalid });
      else if (dep.ask) invalid.push({ field: 'departure', message: 'Ambiguous departure day — choose today or tomorrow.' });
      else g = mergeGoal(g, {}, dep);
    }
    if (patch.windowStartLocal && patch.windowEndLocal && patch.windowStartLocal !== patch.windowEndLocal) {
      g.windowStartLocal = patch.windowStartLocal;
      g.windowEndLocal = patch.windowEndLocal;
    }
    if (patch.laterStartLocal) g.laterStartLocal = patch.laterStartLocal;
    return { goal: g, invalid };
  }

  /** POST /api/app/planner {message?, patch?, goal?, tzOffsetMin?} */
  async function plan(deviceId, body = {}) {
    const t = now();
    const read = readGoal(body.goal);
    if (read.errors) return err(400, 'INVALID_GOAL', { errors: read.errors });
    let goal = read.goal;
    const ctx = await context(deviceId);
    const tz = tzOf(body, ctx.profile);
    const extra = [];
    const confirmations = [];
    let invalid = [];
    const ai = { status: 'not_used', code: null, provider: adapter?.provider ?? null };

    if (body.message !== undefined) {
      const message = typeof body.message === 'string' ? body.message.trim() : '';
      if (!message || message.length > 2000) return err(400, 'BAD_MESSAGE');
      goal.language = detectLanguage(message);
      if (!adapter?.available) {
        Object.assign(ai, { status: 'unavailable', code: 'AI_UNAVAILABLE' });
      } else {
        const recent = await query("SELECT count(*)::int AS n FROM audit_log WHERE device_id = $1 AND action = 'planner_extract' AND at > $2",
          [deviceId, new Date(t - 3600000).toISOString()]);
        if ((recent[0]?.n ?? 0) >= PLANNER_MAX_AI_CALLS_PER_HOUR) return err(429, 'RATE_LIMITED');
        const pending = typeof body.pendingQuestion === 'string' ? body.pendingQuestion.slice(0, 200) : null;
        const r = await extractGoal({ adapter, message, goal, pending, nowMs: t, tzOffsetMin: tz });
        await service.audit(deviceId, 'agent', 'planner_extract', r.ok ? 'ok' : 'error', {
          provider: adapter.provider, code: r.code ?? null, unverified: r.unverified?.map((u) => u.field) ?? [],
        });
        if (!r.ok) {
          Object.assign(ai, { status: 'failed', code: r.code });
        } else {
          ai.status = 'ok';
          const dep = resolveDeparture(r.ext, t, tz);
          if (dep.ask) extra.push(dep.ask);
          if (dep.invalid) invalid.push({ field: 'departure', message: dep.invalid });
          goal = mergeGoal(goal, r.ext, dep);
          invalid = invalid.concat(r.invalid);
          const lang = goal.language === 'ar' ? 'ar' : 'en';
          for (const u of r.unverified) confirmations.push({ field: u.field, question: CONFIRM[lang](u.field, u.value), suggestion: u.value });
        }
      }
    }
    if (body.patch !== undefined) {
      const e = validate(PATCH_SCHEMA, body.patch ?? {});
      if (e.length) return err(400, 'INVALID_PATCH', { errors: e });
      const p = applyPatch(goal, body.patch, t, tz);
      goal = p.goal;
      invalid = invalid.concat(p.invalid);
    }

    const inputs = resolveInputs(goal, { ...ctx, nowMs: t });
    const questions = [...clarifications(goal, inputs, extra), ...confirmations];
    goal.asked = [...new Set([...(goal.asked ?? []), ...questions.map((q) => (q.field.startsWith('departure') ? 'departure' : q.field))])].slice(-12);

    let planOut = null;
    let explanation = null;
    if (!questions.length && invalid.length === 0) {
      planOut = buildPlan(goal, inputs, { assessment: ctx.assessment, nowMs: t, tzOffsetMin: tz });
      const lang = goal.language === 'ar' ? 'ar' : 'en';
      explanation = { text: summarize(planOut, lang, tz), source: 'COMPUTED' };
      if (body.message !== undefined && ai.status === 'ok' && typeof adapter.generateText === 'function') {
        const facts = explanationFacts(planOut, inputs, tz);
        const x = await adapter.generateText({
          system: EXPLAIN_SYSTEM,
          prompt: `Language: ${lang === 'ar' ? 'Arabic' : 'English'}\nComputed plan (JSON):\n${JSON.stringify(facts)}`,
        });
        if (x.ok && explanationIsGrounded(x.text, facts)) explanation = { text: x.text.slice(0, 1500), source: 'AI' };
        else explanation.aiRejected = x.ok ? 'UNGROUNDED_NUMBERS' : x.code;
      }
    }
    await service.audit(deviceId, 'user', 'planner_plan', planOut ? 'ok' : 'needs_input', {
      intent: goal.intent ?? null, questions: questions.map((q) => q.field), scenarios: planOut?.scenarios.map((s) => `${s.id}:${s.feasible}`) ?? [],
    });
    return ok({
      simulationOnly: true,
      goal,
      inputs: inputs.fields,
      notes: inputs.notes,
      questions,
      invalid,
      plan: planOut,
      explanation,
      ai,
      telemetry: { freshness: ctx.assessment.freshness, provenance: ctx.assessment.measurementProvenance },
    });
  }

  /** POST /api/app/planner/approve {goal, scenarioId, tzOffsetMin} — user only, recomputed server-side. */
  async function approve(deviceId, body = {}) {
    const t = now();
    const read = readGoal(body.goal);
    if (read.errors) return err(400, 'INVALID_GOAL', { errors: read.errors });
    if (typeof body.scenarioId !== 'string' || !/^[A-Z_]{2,20}$/.test(body.scenarioId)) return err(400, 'BAD_REQUEST');
    const goal = { ...read.goal, asked: ['departure'] };
    const ctx = await context(deviceId);
    const tz = tzOf(body, ctx.profile);
    const inputs = resolveInputs(goal, { ...ctx, nowMs: t });
    const missing = clarifications(goal, inputs).filter((q) => q.field !== 'departure');
    if (missing.length) return err(409, 'INCOMPLETE_GOAL', { questions: missing });
    const p = buildPlan(goal, inputs, { assessment: ctx.assessment, nowMs: t, tzOffsetMin: tz });
    const s = p.scenarios.find((x) => x.id === body.scenarioId);
    if (!s) return err(404, 'SCENARIO_NOT_FOUND');
    if (!s.feasible) {
      await service.audit(deviceId, 'user', 'planner_approve', 'rejected', { scenario: s.id, reason: s.reason });
      return err(409, 'SCENARIO_NOT_FEASIBLE', { scenarioReason: s.reason, violations: s.violations });
    }
    const f = inputs.fields;
    const spec = {
      goal: p.deadlineMs ? 'DEPART_BY' : 'ESTIMATE',
      targetSocPct: s.targetSocPct,
      currentSocPct: f.currentSocPct.value,
      batteryCapacityKwh: f.batteryCapacityKwh.value,
      ...(f.efficiencyPct.source !== 'ASSUMED' ? { efficiencyPct: f.efficiencyPct.value } : {}),
      ...(p.deadlineMs ? { departureAtMs: p.deadlineMs } : {}),
      ...(f.chargingPowerKw.source === 'USER' ? { assumedPowerW: f.chargingPowerKw.value * 1000 } : {}),
      note: `Planner scenario ${s.id}${s.plannedStartMs ? ` (planned start ${new Date(s.plannedStartMs + tz * 60000).toISOString().slice(11, 16)})` : ''}`,
    };
    const created = await service.createMission(deviceId, spec, 'user');
    if (created.status !== 200) return created;
    let mission = created.body.mission;
    let approved = mission.status === 'ACTIVE';
    let reason = null;
    if (mission.status === 'AWAITING_APPROVAL') {
      const tr = await service.transitionMission(deviceId, mission.id, 'approve', 'user');
      if (tr.status === 200) { mission = tr.body.mission; approved = true; } else reason = tr.body.reason;
    } else if (!approved) {
      reason = mission.statusReason ?? mission.status;
    }
    await service.audit(deviceId, 'user', 'planner_approve', approved ? 'ok' : 'rejected', { scenario: s.id, missionId: mission.id, reason });
    return ok({
      approved,
      reason,
      mission,
      scenario: s,
      note: 'Plan approved for monitoring only. Nothing was sent to the wallbox; charging starts only with your RFID card.',
    });
  }

  return { plan, approve };
}
