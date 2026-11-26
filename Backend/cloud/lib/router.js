// Web-standard router (Request → Response) over the core API. Used by the
// Neon Function entry (index.mjs); the same routes as the Vercel api/ files.
const HEADERS = {
  'content-type': 'application/json',
  'cache-control': 'no-store',
  'strict-transport-security': 'max-age=63072000',
};
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: HEADERS });
// Largest accepted request body (final delivery audit, 2026-11-17). The biggest
// legitimate request (device sync frame) is a few KB.
export const MAX_BODY_BYTES = 256 * 1024;

export function createHandler(api, mc = null) {
  return async function handle(request) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';
    const method = request.method;
    const h = (n) => request.headers.get(n);
    let body = {};
    if (method === 'POST') {
      try {
        const declared = Number(h('content-length') || 0);
        if (declared > MAX_BODY_BYTES) return json(413, { ok: false, reason: 'BODY_TOO_LARGE' });
        const text = await request.text();
        if (text.length > MAX_BODY_BYTES) return json(413, { ok: false, reason: 'BODY_TOO_LARGE' });
        body = text ? JSON.parse(text) : {};
        if (body === null || typeof body !== 'object' || Array.isArray(body)) {
          return json(400, { ok: false, reason: 'BAD_JSON' });
        }
      } catch {
        return json(400, { ok: false, reason: 'BAD_JSON' });
      }
    }
    const ip = (h('x-forwarded-for') || '').split(',')[0].trim() || 'unknown';
    try {
      let r;
      const route = `${method} ${path}`;
      switch (route) {
        case 'GET /':
        case 'GET /api/health':
          r = { status: 200, body: { ok: true, service: 'smartcharge-cloud', protocol: 1 } };
          break;
        case 'POST /api/device/register': r = await api.registerDevice(h('x-registration-key'), body); break;
        case 'POST /api/device/sync': r = await api.deviceSync(h('authorization'), body); break;
        case 'POST /api/device/pair-code': r = await api.devicePairCode(h('authorization'), body); break;
        case 'POST /api/app/pair': r = await api.appPair(ip, body); break;
        case 'GET /api/app/state': r = await api.appState(h('authorization')); break;
        case 'POST /api/app/command': r = await api.appCommand(h('authorization'), body); break;
        case 'GET /api/app/command': r = await api.appCommandStatus(h('authorization'), url.searchParams.get('id') || ''); break;
        // AI Mission Control (lib/mission_control.js)
        case 'GET /api/app/mc/overview': r = mc && await mc.overview(h('authorization')); break;
        case 'GET /api/app/profile': r = mc && await mc.profileGet(h('authorization')); break;
        case 'POST /api/app/profile': r = mc && await mc.profileSet(h('authorization'), body); break;
        case 'POST /api/app/agent': r = mc && await mc.agent(h('authorization'), body); break;
        case 'GET /api/app/missions': r = mc && await mc.missionsList(h('authorization')); break;
        case 'POST /api/app/missions': r = mc && await mc.missionCreate(h('authorization'), body); break;
        case 'POST /api/app/missions/transition': r = mc && await mc.missionTransition(h('authorization'), body); break;
        case 'POST /api/app/simulate': r = mc && await mc.simulate(h('authorization'), body); break;
        case 'GET /api/app/diagnosis': r = mc && await mc.diagnosis(h('authorization')); break;
        case 'GET /api/app/actions': r = mc && await mc.actionsList(h('authorization')); break;
        case 'POST /api/app/actions/decide': r = mc && await mc.actionDecide(h('authorization'), body); break;
        case 'GET /api/app/audit': r = mc && await mc.auditList(h('authorization')); break;
        case 'POST /api/app/planner': r = mc && await mc.plannerPlan(h('authorization'), body); break;
        case 'POST /api/app/planner/approve': r = mc && await mc.plannerApprove(h('authorization'), body); break;
        case 'POST /api/app/assistant': r = mc && await mc.assistantIntent(h('authorization'), body); break;
        case 'POST /api/app/forecast': r = mc && await mc.forecast(h('authorization'), body); break;
        case 'POST /api/app/bill': r = mc && await mc.bill(h('authorization'), body); break;
        default:
          r = null;
      }
      if (!r) r = { status: 404, body: { ok: false, reason: 'NOT_FOUND' } };
      return json(r.status, r.body);
    } catch (e) {
      console.error(e);
      return json(500, { ok: false, reason: 'SERVER_ERROR' });
    }
  };
}
