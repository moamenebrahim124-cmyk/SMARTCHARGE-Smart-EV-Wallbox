// Agent tools. Each tool declares:
//   kind:  READ (read-only) | SIMULATE (no side effects) | MISSION (mission
//          records only, nothing physical) | PHYSICAL_REQUEST (creates a
//          proposal that only the user can approve; never executes)
//   input_schema: validated server-side before run() — model arguments are untrusted.
// Authentication/authorization: tools only ever receive the device id bound to
// the caller's app token; no tool accepts a device id from the model.
import { validate } from './schema.js';

const HHMM = '^([01][0-9]|2[0-3]):[0-5][0-9]$';
const MISSION_SPEC = {
  type: 'object',
  additionalProperties: false,
  required: ['goal'],
  properties: {
    goal: { type: 'string', enum: ['DEPART_BY', 'WINDOW', 'ESTIMATE'], description: 'DEPART_BY: reach a target before a departure time. WINDOW: charge only in a time window. ESTIMATE: feasibility only.' },
    targetEnergyKwh: { type: 'number', minimum: 0.1, maximum: 200, description: 'Energy to deliver at the wall, if the user gave kWh.' },
    targetSocPct: { type: 'number', minimum: 1, maximum: 100, description: 'Target battery % as stated by the user.' },
    currentSocPct: { type: 'number', minimum: 0, maximum: 100, description: 'Current battery % ONLY if the user stated it.' },
    batteryCapacityKwh: { type: 'number', minimum: 1, maximum: 250, description: 'Only if the user stated it (else the profile value is used).' },
    assumedPowerW: { type: 'number', minimum: 100, maximum: 22000, description: 'Only if the user stated the vehicle charging power.' },
    departureLocal: { type: 'string', pattern: HHMM, description: 'Departure time, local 24 h HH:MM.' },
    windowStartLocal: { type: 'string', pattern: HHMM },
    windowEndLocal: { type: 'string', pattern: HHMM },
    usePreferredWindow: { type: 'boolean', description: 'Use the preferred window from the profile.' },
    note: { type: 'string', maxLength: 300 },
  },
};
const NO_INPUT = { type: 'object', additionalProperties: false, properties: {} };

export function buildTools() {
  return [
    {
      name: 'get_wallbox_status', kind: 'READ',
      description: 'Latest wallbox state, faults, contactor, grid, measurements with freshness (LIVE/STALE/OFFLINE/UNKNOWN) and provenance (REAL/UNVERIFIED/SIMULATED).',
      input_schema: NO_INPUT,
      run: (s, d) => s.assess(d),
    },
    {
      name: 'get_recent_telemetry', kind: 'READ',
      description: 'Recorded telemetry samples (about 1/min + state changes) for the last N hours, with the average charging power observed.',
      input_schema: { type: 'object', additionalProperties: false, properties: { hours: { type: 'integer', minimum: 1, maximum: 168 } } },
      run: (s, d, i) => s.history(d, i.hours ?? 6),
    },
    {
      name: 'get_sensor_health', kind: 'READ',
      description: 'Sensor channel status, meter source, calibration and hardware subsystem sources as reported by the ESP32. Software-reported only.',
      input_schema: NO_INPUT,
      run: async (s, d) => {
        const a = await s.assess(d);
        return {
          freshness: a.freshness, sensors: a.sensors, hardware: a.hardware, provenance: a.measurementProvenance,
          note: 'Reported by the ESP32 firmware. This cannot verify the physical sensors.',
        };
      },
    },
    {
      name: 'get_energy_history', kind: 'READ',
      description: 'Per-session energy (Wh) observed in recorded telemetry over the last N hours plus recent state-change events.',
      input_schema: { type: 'object', additionalProperties: false, properties: { hours: { type: 'integer', minimum: 1, maximum: 168 } } },
      run: async (s, d, i) => {
        const h = await s.history(d, i.hours ?? 24);
        return { sessionEnergyWh: h.sessionEnergyWh, provenance: h.provenance, note: h.note, events: await s.events(d, 20) };
      },
    },
    {
      name: 'get_tariff_configuration', kind: 'READ',
      description: 'User-entered profile: tariff, preferred charging window, time zone, vehicle battery capacity and efficiency. configured=false means nothing was entered.',
      input_schema: NO_INPUT,
      run: (s, d) => s.getProfile(d),
    },
    {
      name: 'get_active_missions', kind: 'READ',
      description: 'Charging missions that are not completed/failed/cancelled, with plan and progress.',
      input_schema: NO_INPUT,
      run: async (s, d) => {
        await s.monitor(d);
        return s.listMissions(d, { activeOnly: true });
      },
    },
    {
      name: 'simulate_charging_plan', kind: 'SIMULATE',
      description: 'Digital Twin: simulate one strategy (NOW, WINDOW or CHEAPEST) for a mission spec. Never touches the wallbox; results are SIMULATED.',
      input_schema: {
        type: 'object', additionalProperties: false, required: ['spec', 'strategy'],
        properties: { spec: MISSION_SPEC, strategy: { type: 'string', enum: ['NOW', 'WINDOW', 'CHEAPEST'] } },
      },
      run: async (s, d, i) => unwrap(await s.simulate(d, i.spec, [i.strategy])),
    },
    {
      name: 'compare_charging_strategies', kind: 'SIMULATE',
      description: 'Digital Twin: compare all applicable strategies for a mission spec with an explicit recommendation objective. Results are SIMULATED.',
      input_schema: { type: 'object', additionalProperties: false, required: ['spec'], properties: { spec: MISSION_SPEC } },
      run: async (s, d, i) => unwrap(await s.simulate(d, i.spec)),
    },
    {
      name: 'diagnose_fault', kind: 'READ',
      description: 'Deterministic fault diagnosis: findings classified CONFIRMED_FAULT / PROBABLE_CAUSE / INSUFFICIENT_EVIDENCE / HARDWARE_INSPECTION_REQUIRED with evidence.',
      input_schema: NO_INPUT,
      run: (s, d) => s.diagnosis(d),
    },
    {
      name: 'create_charging_mission', kind: 'MISSION',
      description: 'Create a mission from the user request. The backend validates it, resolves times, simulates it and sets it to AWAITING_APPROVAL (the user approves in the app). Missing inputs leave it in DRAFT with a list of what is missing. Do not fill unknown values.',
      input_schema: { type: 'object', additionalProperties: false, required: ['spec'], properties: { spec: MISSION_SPEC } },
      run: async (s, d, i) => unwrap(await s.createMission(d, i.spec, 'agent')),
    },
    {
      name: 'pause_authorized_mission', kind: 'MISSION',
      description: 'Pause monitoring of an ACTIVE mission (record only — does not change charging).',
      input_schema: { type: 'object', additionalProperties: false, required: ['missionId'], properties: { missionId: { type: 'string', pattern: '^[A-Za-z0-9_-]{8,64}$' } } },
      run: async (s, d, i) => unwrap(await s.transitionMission(d, i.missionId, 'pause', 'agent')),
    },
    {
      name: 'resume_authorized_mission', kind: 'MISSION',
      description: 'Resume a PAUSED or NEEDS_INTERVENTION mission (record only — does not change charging). Requires fresh telemetry and no faults.',
      input_schema: { type: 'object', additionalProperties: false, required: ['missionId'], properties: { missionId: { type: 'string', pattern: '^[A-Za-z0-9_-]{8,64}$' } } },
      run: async (s, d, i) => unwrap(await s.transitionMission(d, i.missionId, 'resume', 'agent')),
    },
    {
      name: 'request_contactor_state_change', kind: 'PHYSICAL_REQUEST',
      description: 'Propose STOP or PAUSE of charging (de-energizing only). This NEVER executes: it creates a proposal the user must approve in the app; the backend and the ESP32 then validate it again. START is impossible (requires an RFID tap at the wallbox) and RESUME is impossible for the assistant (the user resumes in the app).',
      input_schema: {
        type: 'object', additionalProperties: false, required: ['action', 'reason'],
        properties: {
          action: { type: 'string', enum: ['STOP', 'PAUSE', 'RESUME', 'START'] },
          reason: { type: 'string', minLength: 3, maxLength: 300 },
          missionId: { type: 'string', pattern: '^[A-Za-z0-9_-]{8,64}$' },
        },
      },
      run: async (s, d, i) => unwrap(await s.proposeAction(d, i, 'agent')),
    },
  ];
}

/** Handler results ({status, body}) → plain tool output; errors become tool errors. */
function unwrap(r) {
  if (r.status >= 400) {
    const e = new Error(r.body.reason);
    e.toolOutput = r.body;
    throw e;
  }
  const { ok: _ok, ...rest } = r.body;
  return rest;
}

/**
 * Validates and executes one tool call. Never throws; every call is audited.
 * @returns {{ok: boolean, output: any}}
 */
export async function executeTool(tools, service, deviceId, name, input) {
  const tool = tools.find((t) => t.name === name);
  if (!tool) {
    await service.audit(deviceId, 'agent', `tool:${name}`, 'rejected', { reason: 'UNKNOWN_TOOL' });
    return { ok: false, output: { error: 'UNKNOWN_TOOL' } };
  }
  const errors = validate(tool.input_schema, input ?? {});
  if (errors.length) {
    await service.audit(deviceId, 'agent', `tool:${name}`, 'rejected', { reason: 'INVALID_INPUT', errors });
    return { ok: false, output: { error: 'INVALID_INPUT', errors } };
  }
  try {
    const output = await tool.run(service, deviceId, input ?? {});
    await service.audit(deviceId, 'agent', `tool:${name}`, tool.kind === 'PHYSICAL_REQUEST' ? 'proposed' : 'ok', { kind: tool.kind, input });
    return { ok: true, output };
  } catch (e) {
    await service.audit(deviceId, 'agent', `tool:${name}`, 'rejected', { kind: tool.kind, input, error: e.message });
    return { ok: false, output: e.toolOutput ?? { error: 'TOOL_FAILED' } };
  }
}

/** Tool definitions as sent to the model (no handler internals). */
export const toolDefinitions = (tools) => tools.map(({ name, description, input_schema }) => ({ name, description, input_schema }));
