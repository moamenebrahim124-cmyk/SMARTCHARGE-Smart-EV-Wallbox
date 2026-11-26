// Neon Function entry: fetch(Request) → Response. DATABASE_URL is injected by
// Neon from the branch; REGISTRATION_KEY, ANTHROPIC_API_KEY, AGENT_MODEL and
// AGENT_ACTIONS_MODE are function env variables (see .env.example).
import { createAgentRunner } from './lib/agent/agent.js';
import { createApi } from './lib/core.js';
import { createMissionControl } from './lib/mission_control.js';
import { neonHttp } from './lib/neonhttp.js';
import { createHandler } from './lib/router.js';

const query = neonHttp(process.env.DATABASE_URL);
const env = process.env;
let mc = null;
const api = createApi({ query, env, onDeviceSync: (id, telemetry, t, offline) => mc.service.onDeviceSync(id, telemetry, t, offline) });
mc = createMissionControl({ query, env, authApp: api.authApp, agentRunner: createAgentRunner({ env, query }) });
const handler = createHandler(api, mc.handlers);

export default { fetch: (request) => handler(request) };
