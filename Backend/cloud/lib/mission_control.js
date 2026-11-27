// AI Mission Control service: profiles, missions, Digital Twin, diagnosis,
// action proposals/approvals, audit, telemetry history and monitoring.
//
// Authority model
// * Every handler is scoped to the device bound to the app token (authApp).
// * The agent can read, simulate, create missions and PROPOSE physical actions.
//   Only a user decision (decideAction) can turn a proposal into a command, and
//   only through the existing command queue — the ESP32 validates it again.
// * AGENT_ACTIONS_MODE: 'disabled' | 'simulate' (default) | 'live'. In
//   'simulate' an approved action is recorded but never sent, and the result
//   says so explicitly.
import { createHash, randomBytes } from 'node:crypto';

import { COMMAND_TTL_MS } from './core.js';
import { diagnose } from './diagnosis.js';
import {
  TERMINAL, canTransition, evaluateMission, planMission, resolveMission, validateProfile, validateSpec,
} from './missions.js';
import { createAssistantService } from './assistant.js';
import { forecastHandler } from './forecast.js';
import { billHandler } from './tariff.js';
import { createPlannerService } from './planner_service.js';
import { assessTelemetry } from './telemetry.js';
import { compareStrategies, STRATEGIES } from './twin.js';

export const PROPOSAL_TTL_MS = 120000;
export const MIN_COMMAND_INTERVAL_MS = 10000;
export const SAMPLE_EVERY_MS = 60000;
export const SAMPLE_RETENTION_MS = 7 * 24 * 3600 * 1000;
/** Run 6: the firmware buffers at most 120 samples during an outage. */
export const OFFLINE_SAMPLES_MAX = 120;
export const MISSION_DEDUPE_MS = 10 * 60 * 1000;
// AI / mission proposals are ADVISORY and may only move the wallbox to a safer
// state. Anything that can energize the contactor coil (START, RESUME) is never
// proposable: START needs an RFID tap at the wallbox, RESUME is a direct user
// action in the app. The ESP32 enforces the same rule for "ai-" command IDs.
const ACTION_CMD = { STOP: 'STOP_CHARGING', PAUSE: 'PAUSE_CHARGING' };
export const ENERGIZING_ACTIONS = Object.freeze(['START', 'RESUME']);
const ID = /^[A-Za-z0-9_-]{8,64}$/;

const ok = (body) => ({ status: 200, body: { ok: true, ...body } });
const err = (status, reason, extra = {}) => ({ status, body: { ok: false, reason, ...extra } });
const newId = (prefix) => `${prefix}_${randomBytes(9).toString('base64url')}`;
const ms = (v) => (v === null || v === undefined ? null : new Date(v).getTime());
const stable = (v) => (v && typeof v === 'object' && !Array.isArray(v)
  ? `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${stable(v[k])}`).join(',')}}`
  : JSON.stringify(v));

export function createMissionControl({ query, now = () => Date.now(), env = {}, authApp, agentRunner = null }) {
  const ts = (t) => new Date(t).toISOString();
  const actionsMode = () => (['disabled', 'simulate', 'live'].includes(env.AGENT_ACTIONS_MODE) ? env.AGENT_ACTIONS_MODE : 'simulate');

  // ───────────── data access ─────────────
  async function assess(deviceId) {
    const rows = await query('SELECT last_seen, telemetry FROM devices WHERE id = $1', [deviceId]);
    return assessTelemetry(rows[0] ?? null, now());
  }

  async function audit(deviceId, actor, action, outcome, detail) {
    await query('INSERT INTO audit_log (id, device_id, at, actor, action, outcome, detail) VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb)', [
      newId('au'), deviceId, ts(now()), actor, action, outcome, JSON.stringify(detail ?? null),
    ]);
  }

  async function getProfile(deviceId) {
    const rows = await query('SELECT profile, updated_at FROM device_profiles WHERE device_id = $1', [deviceId]);
    if (!rows.length) return { configured: false, ...validateProfile({}).profile };
    return { configured: true, updatedAt: ms(rows[0].updated_at), ...validateProfile(rows[0].profile).profile };
  }

  async function setProfile(deviceId, body) {
    const v = validateProfile(body);
    if (!v.ok) return err(400, 'INVALID_PROFILE', { errors: v.errors });
    const t = ts(now());
    const exists = await query('SELECT device_id FROM device_profiles WHERE device_id = $1', [deviceId]);
    if (exists.length) await query('UPDATE device_profiles SET profile = $1::jsonb, updated_at = $2 WHERE device_id = $3', [JSON.stringify(v.profile), t, deviceId]);
    else await query('INSERT INTO device_profiles (device_id, profile, updated_at) VALUES ($1, $2::jsonb, $3)', [deviceId, JSON.stringify(v.profile), t]);
    await audit(deviceId, 'user', 'set_profile', 'ok', v.profile);
    return ok({ profile: { configured: true, ...v.profile } });
  }

  /** Telemetry history with the evidence quality of every number. */
  async function history(deviceId, hours = 24) {
    const since = ts(now() - Math.min(Math.max(hours, 1), 168) * 3600000);
    const rows = await query(
      'SELECT at, state, power_w, energy_wh, current_a, voltage_v, house_a, session_id, provenance FROM telemetry_samples WHERE device_id = $1 AND at > $2 ORDER BY at',
      [deviceId, since],
    );
    const samples = rows.map((r) => ({
      at: ms(r.at), state: r.state, powerW: r.power_w, energyWh: r.energy_wh, currentA: r.current_a,
      voltageV: r.voltage_v, houseA: r.house_a, sessionId: r.session_id, provenance: r.provenance,
    }));
    const charging = samples.filter((s) => s.state === 'CHARGING' && s.powerW > 100);
    const provs = [...new Set(charging.map((s) => s.provenance))];
    // Energy per session = max session energy observed (sessions can span samples).
    const bySession = new Map();
    for (const s of samples) if (s.sessionId && s.energyWh !== null) bySession.set(s.sessionId, Math.max(bySession.get(s.sessionId) ?? 0, s.energyWh));
    return {
      hours,
      label: 'MEASURED_HISTORY',
      samples: samples.slice(-200),
      sampleCount: samples.length,
      avgChargingPowerW: charging.length ? Math.round(charging.reduce((a, s) => a + s.powerW, 0) / charging.length) : null,
      provenance: provs.length === 1 ? provs[0] : provs.length ? 'MIXED' : null,
      sessionEnergyWh: Object.fromEntries(bySession),
      note: samples.length ? 'Sampled about once per minute and on state changes; gaps mean no data.' : 'No telemetry history recorded in this period.',
    };
  }

  async function events(deviceId, limit = 20) {
    const rows = await query('SELECT at, kind, from_state, to_state, detail FROM device_events WHERE device_id = $1 ORDER BY at DESC LIMIT $2', [deviceId, limit]);
    return rows.map((r) => ({ at: ms(r.at), kind: r.kind, from: r.from_state, to: r.to_state, detail: r.detail }));
  }

  // ───────────── missions ─────────────
  const missionView = (r) => ({
    id: r.id, status: r.status, statusReason: r.status_reason, spec: r.spec, resolved: r.resolved, plan: r.plan,
    progress: r.progress, createdBy: r.created_by, createdAt: ms(r.created_at), updatedAt: ms(r.updated_at),
    activatedAt: ms(r.activated_at), version: r.version,
  });

  async function listMissions(deviceId, { activeOnly = false } = {}) {
    const rows = await query('SELECT * FROM missions WHERE device_id = $1 ORDER BY created_at DESC LIMIT 20', [deviceId]);
    const list = rows.map(missionView);
    return activeOnly ? list.filter((m) => !TERMINAL.has(m.status)) : list;
  }

  /** Validate → resolve → simulate. Persisted at the furthest valid stage. */
  async function createMission(deviceId, spec, createdBy) {
    const v = validateSpec(spec);
    if (!v.ok) {
      await audit(deviceId, createdBy, 'create_mission', 'rejected', { errors: v.errors });
      return err(400, 'INVALID_MISSION', { errors: v.errors });
    }
    const t = now();
    const dedupeKey = createHash('sha256').update(stable(spec)).digest('hex');
    const dup = await query(
      "SELECT * FROM missions WHERE device_id = $1 AND dedupe_key = $2 AND created_at > $3 AND status NOT IN ('COMPLETED','FAILED','CANCELLED')",
      [deviceId, dedupeKey, ts(t - MISSION_DEDUPE_MS)],
    );
    if (dup.length) return ok({ duplicate: true, mission: missionView(dup[0]) });

    const [a, profile, hist] = await Promise.all([assess(deviceId), getProfile(deviceId), history(deviceId, 24)]);
    const r = resolveMission(spec, { now: t, profile, assessment: a, history: hist });
    const transitions = [{ to: 'DRAFT', at: t }];
    let status = 'DRAFT';
    let plan = null;
    let reason = r.ok ? null : [...r.errors, ...r.missing.map((m) => `missing: ${m}`)].join('; ');
    if (r.ok) {
      status = 'VALIDATED';
      transitions.push({ to: status, at: t });
      plan = planMission(spec, r.resolved, t);
      status = 'SIMULATED';
      transitions.push({ to: status, at: t });
      status = 'AWAITING_APPROVAL';
      transitions.push({ to: status, at: t });
      if (!plan.recommended) reason = 'No simulated strategy meets the target — see plan for reasons.';
    }
    const id = newId('ms');
    await query(
      `INSERT INTO missions (id, device_id, status, status_reason, spec, resolved, plan, progress, created_by, dedupe_key, created_at, updated_at)
       VALUES ($1, $2, $3, $4, $5::jsonb, $6::jsonb, $7::jsonb, $8::jsonb, $9, $10, $11, $11)`,
      [id, deviceId, status, reason, JSON.stringify(spec), JSON.stringify({ ...r.resolved, assumptions: r.assumptions }),
        plan ? JSON.stringify(plan) : null, JSON.stringify({ transitions, missing: r.missing, errors: r.errors }),
        createdBy, dedupeKey, ts(t)],
    );
    await audit(deviceId, createdBy, 'create_mission', 'ok', { missionId: id, status });
    const rows = await query('SELECT * FROM missions WHERE id = $1', [id]);
    return ok({ mission: missionView(rows[0]) });
  }

  async function updateMission(m, patch) {
    const sets = [];
    const params = [];
    for (const [col, val] of Object.entries(patch)) {
      params.push(val);
      sets.push(['progress', 'plan', 'resolved'].includes(col) ? `${col} = $${params.length}::jsonb` : `${col} = $${params.length}`);
    }
    params.push(ts(now()), m.id, m.version);
    const rows = await query(
      `UPDATE missions SET ${sets.join(', ')}, updated_at = $${params.length - 2}, version = version + 1 WHERE id = $${params.length - 1} AND version = $${params.length} RETURNING id`,
      params,
    );
    return rows.length === 1; // false → someone else changed it first (race lost)
  }

  /** User/agent lifecycle actions. `approve` is user-only. */
  async function transitionMission(deviceId, id, action, actor) {
    if (!ID.test(id || '')) return err(400, 'BAD_REQUEST');
    const target = { approve: 'ACTIVE', pause: 'PAUSED', resume: 'ACTIVE', cancel: 'CANCELLED' }[action];
    if (!target) return err(400, 'BAD_ACTION');
    if (action === 'approve' && actor !== 'user') return err(403, 'USER_APPROVAL_REQUIRED');
    const rows = await query('SELECT * FROM missions WHERE id = $1 AND device_id = $2', [id, deviceId]);
    if (!rows.length) return err(404, 'NOT_FOUND');
    const m = missionView(rows[0]);
    if (m.status === target) return ok({ mission: m, unchanged: true });
    if (!canTransition(m.status, target) || (action === 'resume' && m.status === 'AWAITING_APPROVAL')) {
      await audit(deviceId, actor, `mission_${action}`, 'rejected', { missionId: id, from: m.status });
      return err(409, 'INVALID_TRANSITION', { from: m.status, to: target });
    }
    const a = await assess(deviceId);
    if (target === 'ACTIVE') {
      if (!a.usable) return err(409, 'TELEMETRY_UNAVAILABLE', { freshness: a.freshness });
      if (a.faults.length) return err(409, 'ACTIVE_FAULTS', { faults: a.faults });
      const active = await query("SELECT id FROM missions WHERE device_id = $1 AND status = 'ACTIVE' AND id <> $2", [deviceId, id]);
      if (active.length) return err(409, 'ANOTHER_MISSION_ACTIVE', { missionId: active[0].id });
    }
    const progress = { ...(m.progress || {}), transitions: [...(m.progress?.transitions || []), { to: target, at: now(), by: actor }] };
    const patch = { status: target, status_reason: null, progress: JSON.stringify(progress) };
    if (action === 'approve') {
      // Baseline: energy already in the running session is not mission energy.
      Object.assign(progress, { deliveredWh: 0, lastSessionId: a.session?.id ?? null, lastSessionWh: a.session?.energyWh ?? 0 });
      patch.progress = JSON.stringify(progress);
      patch.activated_at = ts(now());
    }
    if (!(await updateMission(m, patch))) return err(409, 'CONCURRENT_UPDATE');
    await audit(deviceId, actor, `mission_${action}`, 'ok', { missionId: id, from: m.status, to: target });
    const out = await query('SELECT * FROM missions WHERE id = $1', [id]);
    return ok({ mission: missionView(out[0]) });
  }

  /** Re-evaluates ACTIVE missions against the latest data (event-driven). */
  async function monitor(deviceId) {
    const rows = await query("SELECT * FROM missions WHERE device_id = $1 AND status = 'ACTIVE'", [deviceId]);
    if (!rows.length) return;
    const a = await assess(deviceId);
    for (const row of rows) {
      const m = { ...missionView(row), activatedAtMs: ms(row.activated_at) };
      const r = evaluateMission(m, a, now());
      if (!r) continue;
      const progress = { ...(m.progress || {}), ...r.progress };
      const patch = { progress: JSON.stringify(progress) };
      if (r.status && canTransition(m.status, r.status)) {
        progress.transitions = [...(m.progress?.transitions || []), { to: r.status, at: now(), by: 'system', reason: r.reason }];
        Object.assign(patch, { status: r.status, status_reason: r.reason, progress: JSON.stringify(progress) });
      }
      if ((await updateMission(m, patch)) && r.status) {
        await audit(deviceId, 'system', 'mission_monitor', 'ok', { missionId: m.id, to: r.status, reason: r.reason });
      }
    }
  }

  // ───────────── simulation / diagnosis ─────────────
  async function simulate(deviceId, spec, strategies) {
    const v = validateSpec(spec);
    if (!v.ok) return err(400, 'INVALID_MISSION', { errors: v.errors });
    const list = Array.isArray(strategies) && strategies.length ? strategies.filter((s) => STRATEGIES.includes(s)) : STRATEGIES;
    const [a, profile, hist] = await Promise.all([assess(deviceId), getProfile(deviceId), history(deviceId, 24)]);
    const r = resolveMission(spec, { now: now(), profile, assessment: a, history: hist });
    if (!r.ok) return ok({ label: 'SIMULATED', feasible: false, missing: r.missing, errors: r.errors });
    const res = r.resolved;
    const cmp = compareStrategies({
      startMs: now(), tzOffsetMin: res.tzOffsetMin, powerW: res.powerW, powerBasis: res.powerBasis, targetWh: res.targetWh,
      deadlineMs: res.deadlineMs ?? null, window: res.window ?? null, tariff: res.tariff, voltageV: res.voltageV,
      chargerLimitA: res.chargerLimitA, house: res.house, uncertaintyPct: res.uncertaintyPct,
    }, list);
    return ok({ ...cmp, resolved: { ...res, assumptions: r.assumptions } });
  }

  async function diagnosis(deviceId) {
    const [a, ev] = await Promise.all([assess(deviceId), events(deviceId, 20)]);
    return { ...diagnose(a, ev), telemetry: { freshness: a.freshness, ageMs: a.ageMs, provenance: a.measurementProvenance } };
  }

  // ───────────── physical action proposals ─────────────
  const proposalView = (r) => ({
    id: r.id, action: r.action, reason: r.reason, missionId: r.mission_id, proposedBy: r.proposed_by, status: r.status,
    createdAt: ms(r.created_at), expiresAt: ms(r.expires_at), decidedAt: ms(r.decided_at), commandId: r.command_id, result: r.result,
  });

  async function proposeAction(deviceId, { action, reason, missionId }, proposedBy) {
    if (action === 'START') {
      await audit(deviceId, proposedBy, 'propose_action', 'rejected', { action, reason: 'START_REQUIRES_LOCAL_RFID' });
      return err(403, 'START_REQUIRES_LOCAL_RFID', { message: 'Charging can only be started by an RFID tap at the wallbox.' });
    }
    if (action === 'RESUME') {
      await audit(deviceId, proposedBy, 'propose_action', 'rejected', { action, reason: 'RESUME_REQUIRES_USER' });
      return err(403, 'RESUME_REQUIRES_USER', {
        message: 'The assistant cannot re-energize the charger. Resume it yourself with the RESUME button in the app (the wallbox checks it again).',
      });
    }
    if (!ACTION_CMD[action]) return err(400, 'BAD_ACTION');
    const t = now();
    await query("UPDATE action_proposals SET status = 'expired' WHERE device_id = $1 AND status = 'pending' AND expires_at < $2", [deviceId, ts(t)]);
    const same = await query("SELECT * FROM action_proposals WHERE device_id = $1 AND action = $2 AND status = 'pending'", [deviceId, action]);
    if (same.length) return ok({ duplicate: true, proposal: proposalView(same[0]) });
    const id = newId('ap');
    await query(
      'INSERT INTO action_proposals (id, device_id, action, reason, mission_id, proposed_by, status, created_at, expires_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)',
      [id, deviceId, action, String(reason || '').slice(0, 300), missionId ?? null, proposedBy, 'pending', ts(t), ts(t + PROPOSAL_TTL_MS)],
    );
    await audit(deviceId, proposedBy, 'propose_action', 'proposed', { proposalId: id, action, reason });
    const rows = await query('SELECT * FROM action_proposals WHERE id = $1', [id]);
    return ok({ proposal: proposalView(rows[0]), mode: actionsMode() });
  }

  /** Deterministic pre-checks for a physical action (backend layer; the ESP32 checks again). */
  function checkAction(action, a) {
    if (a.freshness !== 'LIVE') return 'TELEMETRY_NOT_LIVE';
    if (action === 'STOP' && !['CHARGING', 'PAUSED', 'READY'].includes(a.state)) return `INVALID_STATE:${a.state}`;
    if (action === 'PAUSE' && a.state !== 'CHARGING') return `INVALID_STATE:${a.state}`;
    return null;
  }

  async function decideAction(deviceId, { proposalId, decision }) {
    if (!ID.test(proposalId || '') || !['approve', 'reject'].includes(decision)) return err(400, 'BAD_REQUEST');
    const t = now();
    const rows = await query('SELECT * FROM action_proposals WHERE id = $1 AND device_id = $2', [proposalId, deviceId]);
    if (!rows.length) return err(404, 'NOT_FOUND');
    const p = proposalView(rows[0]);
    if (p.status !== 'pending') return ok({ proposal: p, unchanged: true }); // idempotent retry
    const finish = async (status, result, commandId = null) => {
      const claimed = await query(
        "UPDATE action_proposals SET status = $1, result = $2::jsonb, decided_at = $3, command_id = $4 WHERE id = $5 AND status = 'pending' RETURNING id",
        [status, JSON.stringify(result), ts(t), commandId, proposalId],
      );
      const cur = proposalView((await query('SELECT * FROM action_proposals WHERE id = $1', [proposalId]))[0]);
      return { claimed: claimed.length === 1, proposal: cur };
    };
    if (p.expiresAt < t) {
      const r = await finish('expired', { reason: 'EXPIRED' });
      return err(409, 'EXPIRED', { proposal: r.proposal });
    }
    if (decision === 'reject') {
      const r = await finish('rejected', { reason: 'REJECTED_BY_USER' });
      await audit(deviceId, 'user', 'decide_action', 'rejected', { proposalId, action: p.action });
      return ok({ proposal: r.proposal });
    }
    const mode = actionsMode();
    if (mode === 'disabled') {
      const r = await finish('blocked', { reason: 'HARDWARE_INTEGRATION_DISABLED' });
      await audit(deviceId, 'user', 'decide_action', 'rejected', { proposalId, reason: 'HARDWARE_INTEGRATION_DISABLED' });
      return err(409, 'HARDWARE_INTEGRATION_DISABLED', { proposal: r.proposal });
    }
    const a = await assess(deviceId);
    const blocked = checkAction(p.action, a);
    if (blocked) {
      const r = await finish('blocked', { reason: blocked });
      await audit(deviceId, 'user', 'decide_action', 'rejected', { proposalId, action: p.action, reason: blocked });
      return err(409, 'SAFETY_CHECK_FAILED', { detail: blocked, proposal: r.proposal });
    }
    if (mode === 'simulate') {
      const r = await finish('simulated', {
        sent: false, reason: 'HARDWARE_INTEGRATION_UNAVAILABLE',
        message: 'Simulation mode: the command passed backend checks but was NOT sent to the wallbox.',
        wouldSend: ACTION_CMD[p.action],
      });
      await audit(deviceId, 'user', 'decide_action', 'simulated', { proposalId, action: p.action });
      return ok({ proposal: r.proposal });
    }
    // live: rate limit, then the existing command queue (ESP32 re-validates).
    const recent = await query("SELECT count(*)::int AS n FROM action_proposals WHERE device_id = $1 AND status = 'sent' AND decided_at > $2", [deviceId, ts(t - MIN_COMMAND_INTERVAL_MS)]);
    if ((recent[0]?.n ?? 0) > 0) return err(429, 'RATE_LIMITED', { retryAfterMs: MIN_COMMAND_INTERVAL_MS });
    const commandId = `ai-${proposalId}`;
    const r = await finish('sent', { sent: true, cmd: ACTION_CMD[p.action] }, commandId);
    if (r.claimed) {
      const dup = await query('SELECT id FROM commands WHERE id = $1', [commandId]);
      if (!dup.length) {
        await query('INSERT INTO commands (id, device_id, cmd, args, created_at, expires_at) VALUES ($1, $2, $3, NULL, $4, $5)', [
          commandId, deviceId, ACTION_CMD[p.action], ts(t), ts(t + COMMAND_TTL_MS),
        ]);
      }
      await audit(deviceId, 'user', 'decide_action', 'ok', { proposalId, action: p.action, commandId });
    }
    return ok({ proposal: r.proposal });
  }

  async function listActions(deviceId) {
    await query("UPDATE action_proposals SET status = 'expired' WHERE device_id = $1 AND status = 'pending' AND expires_at < $2", [deviceId, ts(now())]);
    const rows = await query('SELECT * FROM action_proposals WHERE device_id = $1 ORDER BY created_at DESC LIMIT 20', [deviceId]);
    const list = rows.map(proposalView);
    // Attach the device's actual acknowledgement for sent commands.
    for (const p of list) {
      if (!p.commandId) continue;
      const c = await query('SELECT status, reason FROM commands WHERE id = $1 AND device_id = $2', [p.commandId, deviceId]);
      p.command = c[0] ? { status: c[0].status, reason: c[0].reason } : null;
    }
    return list;
  }

  async function listAudit(deviceId, limit = 50) {
    const rows = await query('SELECT id, at, actor, action, outcome, detail FROM audit_log WHERE device_id = $1 ORDER BY at DESC LIMIT $2', [deviceId, limit]);
    return rows.map((r) => ({ id: r.id, at: ms(r.at), actor: r.actor, action: r.action, outcome: r.outcome, detail: r.detail }));
  }

  // ───────────── device sync hook ─────────────
  async function onDeviceSync(deviceId, telemetry, t, offline = null) {
    // Run 6 comm-loss policy: samples the wallbox buffered while OFFLINE are
    // stored at their original time (t - ageS), oldest first, before the live frame.
    if (offline && Array.isArray(offline.samples)) {
      const prov = telemetry ? assessTelemetry({ last_seen: ts(t), telemetry }, t).measurementProvenance : 'UNKNOWN';
      const n = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
      let stored = 0;
      for (const smp of offline.samples.slice(0, OFFLINE_SAMPLES_MAX)) {
        const age = n(smp?.ageS);
        if (age === null || age < 0 || age * 1000 > SAMPLE_RETENTION_MS) continue;
        await query(
          'INSERT INTO telemetry_samples (device_id, at, state, power_w, energy_wh, current_a, voltage_v, house_a, session_id, provenance) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)',
          [deviceId, ts(t - age * 1000), typeof smp.state === 'string' ? smp.state.slice(0, 20) : null, n(smp.powerW), n(smp.energyWh),
            n(smp.currentA), n(smp.voltageV), null, null, prov],
        );
        stored++;
      }
      await query('INSERT INTO device_events (device_id, at, kind, from_state, to_state, detail) VALUES ($1, $2, $3, $4, $5, $6)', [
        deviceId, ts(t), 'RECONNECTED', null, null,
        `offline ${Math.round(n(offline.outageS) ?? 0)} s; ${stored} buffered samples synced`,
      ]);
    }
    if (telemetry) {
      const a = assessTelemetry({ last_seen: ts(t), telemetry }, t);
      const last = await query('SELECT at, state FROM telemetry_samples WHERE device_id = $1 ORDER BY at DESC LIMIT 1', [deviceId]);
      const prevState = last[0]?.state ?? null;
      const changed = prevState !== a.state;
      if (!last.length || changed || t - ms(last[0].at) >= SAMPLE_EVERY_MS) {
        const m = a.measurements;
        await query(
          'INSERT INTO telemetry_samples (device_id, at, state, power_w, energy_wh, current_a, voltage_v, house_a, session_id, provenance) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)',
          [deviceId, ts(t), a.state, m.powerW, a.session?.energyWh ?? m.energyWh, m.currentA, m.voltageV,
            a.loadManagement.realDataAvailable ? a.loadManagement.houseCurrentA : null, a.session?.id ?? null, a.measurementProvenance],
        );
        await query('DELETE FROM telemetry_samples WHERE device_id = $1 AND at < $2', [deviceId, ts(t - SAMPLE_RETENTION_MS)]);
      }
      if (last.length && changed) {
        await query('INSERT INTO device_events (device_id, at, kind, from_state, to_state, detail) VALUES ($1, $2, $3, $4, $5, $6)', [
          deviceId, ts(t), 'STATE', prevState, a.state,
          [a.faults.length ? `faults: ${a.faults.join(',')}` : null, a.loadManagement.pausedByLoadManager ? `load manager: ${a.loadManagement.reason ?? ''}` : null]
            .filter(Boolean).join('; ') || null,
        ]);
      }
    }
    await monitor(deviceId);
  }

  // ───────────── HTTP handlers (app token → device scope) ─────────────
  const withApp = (fn) => async (authorization, ...args) => {
    const app = await authApp(authorization);
    if (!app) return err(401, 'UNAUTHORIZED');
    return fn(app.device_id, ...args);
  };

  const service = {
    assess, audit, getProfile, setProfile, history, events, listMissions, createMission, transitionMission,
    monitor, simulate, diagnosis, proposeAction, decideAction, listActions, listAudit, onDeviceSync, actionsMode,
  };

  const planner = createPlannerService({ service, adapter: agentRunner?.adapter ?? null, query, now });
  // Run 2 assistant: intent extraction only (the app's Twin computes, the app's Simulator executes).
  const assistant = createAssistantService({ service, adapter: agentRunner?.adapter ?? null, query, now });

  const handlers = {
    plannerPlan: withApp((d, body) => planner.plan(d, body || {})),
    plannerApprove: withApp((d, body) => planner.approve(d, body || {})),
    assistantIntent: withApp((d, body) => assistant.extract(d, body || {})),
    // Run 3 monthly consumption forecast: pure computation on the posted kWh (no device state).
    forecast: withApp((_d, body) => forecastHandler(body || {})),
    // Run 7 bill calculation (Egyptian segmented tariff, July 2026 bill = 462.0 EGP): pure computation.
    bill: withApp((_d, body) => billHandler(body || {})),
    profileGet: withApp(async (d) => ok({ profile: await getProfile(d) })),
    profileSet: withApp((d, body) => setProfile(d, body)),
    missionsList: withApp(async (d) => {
      await monitor(d);
      return ok({ missions: await listMissions(d) });
    }),
    missionCreate: withApp((d, body) => createMission(d, body?.spec, 'user')),
    missionTransition: withApp((d, body) => transitionMission(d, body?.id, body?.action, 'user')),
    simulate: withApp((d, body) => simulate(d, body?.spec, body?.strategies)),
    diagnosis: withApp(async (d) => ok({ diagnosis: await diagnosis(d) })),
    actionsList: withApp(async (d) => ok({ actions: await listActions(d), mode: actionsMode() })),
    actionDecide: withApp((d, body) => decideAction(d, body || {})),
    auditList: withApp(async (d) => ok({ audit: await listAudit(d) })),
    overview: withApp(async (d) => {
      await monitor(d);
      const a = await assess(d);
      return ok({
        telemetry: a, profile: await getProfile(d), missions: await listMissions(d, { activeOnly: true }),
        actions: (await listActions(d)).filter((p) => p.status === 'pending'), actionsMode: actionsMode(),
        aiAvailable: Boolean(agentRunner?.available),
      });
    }),
    agent: withApp(async (d, body) => {
      if (!agentRunner?.available) return err(503, 'AI_UNAVAILABLE', { message: 'No model provider is configured on the server.' });
      return agentRunner.run(service, d, body || {});
    }),
  };
  return { service, handlers };
}
