// SmartCharge cloud relay — request handlers (framework- and database-agnostic).
//
// The phone app and the ESP32 never talk directly over the internet. Both call
// this HTTPS API; the ESP32 only makes outbound requests (no port forwarding).
//
// Security model
// * Device identity: per-device secret (64 hex chars) generated ON the device,
//   registered once with the deployment's REGISTRATION_KEY; stored as SHA-256.
// * App identity: an app token issued after pairing with a one-time 8-digit code
//   that the wallbox shows locally (TFT/serial, 10 min, single use); stored as
//   SHA-256. A token is bound to exactly one device → no cross-device access.
// * Commands: client-generated unique id (duplicate → rejected), short expiry
//   (15 s), allow-listed command names, acknowledged by the device. The ESP32
//   validates every command itself (state machine, RFID authorization binding,
//   faults); the cloud can never energize anything on its own.
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';

export const COMMAND_TTL_MS = 15000;
export const PAIR_CODE_TTL_MS = 10 * 60 * 1000;
export const ONLINE_WINDOW_MS = 25000;
export const WATCH_MS = 30000;
export const PAIR_FAIL_LIMIT = 10;
export const PAIR_FAIL_WINDOW_MS = 10 * 60 * 1000;

export const APP_COMMANDS = new Set([
  'REQUEST_AUTHORIZATION', 'CANCEL_AUTHORIZATION', 'START_CHARGING', 'STOP_CHARGING',
  'PAUSE_CHARGING', 'RESUME_CHARGING', 'CLEAR_FAULTS', 'SET_CONFIG',
  'GET_STATUS', 'GET_SESSIONS', 'GET_SESSION', 'GET_EVENTS',
]);

export const sha256 = (s) => createHash('sha256').update(String(s)).digest('hex');

function safeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  return timingSafeEqual(Buffer.from(a), Buffer.from(b));
}

const ok = (body) => ({ status: 200, body });
const err = (status, reason, extra = {}) => ({ status, body: { ok: false, reason, ...extra } });

const DEVICE_ID = /^[A-Za-z0-9-]{3,32}$/;
const SECRET = /^[0-9a-f]{64}$/;
const CMD_ID = /^[A-Za-z0-9_.:-]{8,64}$/;
const PAIR_CODE = /^[0-9]{8}$/;

/**
 * @param {object} deps
 * @param {(text: string, params?: any[]) => Promise<any[]>} deps.query  parameterized SQL → rows
 * @param {() => number} [deps.now]  epoch ms
 * @param {{REGISTRATION_KEY?: string}} deps.env
 * @param {(line: string) => void} [deps.log]  security log (defaults to console.warn)
 * @param {(deviceId: string, telemetry: object|null, t: number) => Promise<void>} [deps.onDeviceSync]
 *   called after every authenticated device sync (Mission Control monitoring);
 *   its failures are logged and never fail the sync.
 */
export function createApi({ query, now = () => Date.now(), env, onDeviceSync, log = (l) => console.warn(l) }) {
  const ts = (ms) => new Date(ms).toISOString();

  // ── Auth helpers ──
  async function authDevice(authorization) {
    const m = /^Device ([A-Za-z0-9-]{3,32}):([0-9a-f]{64})$/.exec(authorization || '');
    if (!m) return null;
    const rows = await query('SELECT id, secret_hash, name FROM devices WHERE id = $1', [m[1]]);
    if (!rows.length || !safeEqualHex(rows[0].secret_hash, sha256(m[2]))) return null;
    return rows[0];
  }

  async function authApp(authorization) {
    const m = /^Bearer ([A-Za-z0-9_-]{32,128})$/.exec(authorization || '');
    if (!m) return null;
    const rows = await query(
      'SELECT t.device_id, d.name FROM app_tokens t JOIN devices d ON d.id = t.device_id WHERE t.token_hash = $1 AND t.revoked = false',
      [sha256(m[1])],
    );
    if (!rows.length) return null;
    await query('UPDATE app_tokens SET last_used = $1 WHERE token_hash = $2', [ts(now()), sha256(m[1])]);
    return rows[0];
  }

  async function expireCommands(deviceId) {
    await query(
      "UPDATE commands SET status = 'expired', reason = 'EXPIRED' WHERE device_id = $1 AND status IN ('pending','delivered') AND expires_at < $2",
      [deviceId, ts(now())],
    );
  }

  // ── Device endpoints ──

  /** POST /api/device/register  (header X-Registration-Key) {deviceId, secret} */
  async function registerDevice(regKey, body) {
    const key = env.REGISTRATION_KEY || '';
    if (!key || typeof regKey !== 'string' || sha256(regKey) !== sha256(key)) return err(401, 'BAD_REGISTRATION_KEY');
    const { deviceId, secret, name } = body || {};
    if (!DEVICE_ID.test(deviceId || '') || !SECRET.test(secret || '')) return err(400, 'BAD_REQUEST');
    const existing = await query('SELECT id FROM devices WHERE id = $1', [deviceId]);
    if (existing.length) {
      await query('UPDATE devices SET secret_hash = $1 WHERE id = $2', [sha256(secret), deviceId]);
    } else {
      await query('INSERT INTO devices (id, secret_hash, name) VALUES ($1, $2, $3)', [
        deviceId, sha256(secret), typeof name === 'string' ? name.slice(0, 40) : deviceId,
      ]);
    }
    return ok({ ok: true, deviceId });
  }

  /** POST /api/device/sync  {telemetry, acks:[{id, ok, reason, data}], offline?} → pending commands
   *  offline (Run 6, first sync after a communication loss): {outageS, samples:[{ageS, state, voltageV,
   *  currentA, powerW, energyWh}], sessions:[...], events:[...]} — passed to onDeviceSync. */
  async function deviceSync(authorization, body) {
    const dev = await authDevice(authorization);
    if (!dev) return err(401, 'UNAUTHORIZED');
    const t = now();
    const telemetry = body && typeof body.telemetry === 'object' ? body.telemetry : null;
    const bootId = telemetry?.device?.bootId ?? null;
    const name = typeof telemetry?.device?.name === 'string' ? telemetry.device.name.slice(0, 40) : null;
    await query(
      'UPDATE devices SET last_seen = $1, telemetry = COALESCE($2::jsonb, telemetry), boot_id = COALESCE($3, boot_id), name = COALESCE($4, name) WHERE id = $5',
      [ts(t), telemetry ? JSON.stringify(telemetry) : null, bootId, name, dev.id],
    );
    // Acknowledgements: only for this device's own commands (cross-device safe).
    for (const a of Array.isArray(body?.acks) ? body.acks.slice(0, 20) : []) {
      if (!a || !CMD_ID.test(a.id || '')) continue;
      await query(
        "UPDATE commands SET status = $1, reason = $2, data = $3::jsonb, acked_at = $4 WHERE id = $5 AND device_id = $6 AND status IN ('pending','delivered')",
        [a.ok ? 'ok' : 'rejected', a.ok ? null : String(a.reason || 'REJECTED').slice(0, 40),
          a.data === undefined ? null : JSON.stringify(a.data), ts(t), a.id, dev.id],
      );
    }
    await expireCommands(dev.id);
    if (onDeviceSync) {
      try {
        await onDeviceSync(dev.id, telemetry, t, body && typeof body.offline === 'object' ? body.offline : null);
      } catch (e) {
        console.error('onDeviceSync', e);
      }
    }
    const pending = await query(
      "SELECT id, cmd, args, expires_at FROM commands WHERE device_id = $1 AND status = 'pending' AND expires_at > $2 ORDER BY created_at LIMIT 5",
      [dev.id, ts(t)],
    );
    for (const c of pending) {
      await query("UPDATE commands SET status = 'delivered' WHERE id = $1 AND device_id = $2", [c.id, dev.id]);
    }
    const watch = await query('SELECT watch_until FROM devices WHERE id = $1', [dev.id]);
    const watching = watch[0]?.watch_until && new Date(watch[0].watch_until).getTime() > t;
    return ok({
      ok: true,
      now: t,
      pollMs: watching ? 1500 : 10000,
      commands: pending.map((c) => ({
        id: c.id, cmd: c.cmd, args: c.args ?? undefined, expiresAt: new Date(c.expires_at).getTime(),
      })),
    });
  }

  /** POST /api/device/pair-code  {code: "12345678"} → the app can pair for 10 min */
  async function devicePairCode(authorization, body) {
    const dev = await authDevice(authorization);
    if (!dev) return err(401, 'UNAUTHORIZED');
    if (!PAIR_CODE.test(body?.code || '')) return err(400, 'BAD_REQUEST');
    await query('DELETE FROM pair_codes WHERE device_id = $1', [dev.id]);
    await query('INSERT INTO pair_codes (code_hash, device_id, expires_at) VALUES ($1, $2, $3)', [
      sha256(`pair:${body.code}`), dev.id, ts(now() + PAIR_CODE_TTL_MS),
    ]);
    return ok({ ok: true, expiresInS: PAIR_CODE_TTL_MS / 1000 });
  }

  // ── App endpoints ──

  /** POST /api/app/pair  {code} → {token, deviceId, name} */
  async function appPair(ip, body) {
    const t = now();
    const fails = await query('SELECT count(*)::int AS n FROM pair_failures WHERE ip = $1 AND at > $2', [
      String(ip || '?'), ts(t - PAIR_FAIL_WINDOW_MS),
    ]);
    if ((fails[0]?.n ?? 0) >= PAIR_FAIL_LIMIT) return err(429, 'TOO_MANY_ATTEMPTS');
    const code = String(body?.code || '').replace(/\D/g, '');
    const rows = PAIR_CODE.test(code)
      ? await query('SELECT device_id FROM pair_codes WHERE code_hash = $1 AND used = false AND expires_at > $2', [
        sha256(`pair:${code}`), ts(t),
      ])
      : [];
    if (!rows.length) {
      await query('INSERT INTO pair_failures (ip, at) VALUES ($1, $2)', [String(ip || '?'), ts(t)]);
      return err(401, 'INVALID_OR_EXPIRED_CODE');
    }
    await query('UPDATE pair_codes SET used = true WHERE code_hash = $1', [sha256(`pair:${code}`)]);
    const token = randomBytes(32).toString('base64url');
    await query('INSERT INTO app_tokens (token_hash, device_id) VALUES ($1, $2)', [sha256(token), rows[0].device_id]);
    const dev = await query('SELECT id, name FROM devices WHERE id = $1', [rows[0].device_id]);
    return ok({ ok: true, token, deviceId: dev[0].id, name: dev[0].name });
  }

  /** GET /api/app/state → device status + latest telemetry; marks the device as watched */
  async function appState(authorization) {
    const app = await authApp(authorization);
    if (!app) return err(401, 'UNAUTHORIZED');
    const t = now();
    await query('UPDATE devices SET watch_until = $1 WHERE id = $2', [ts(t + WATCH_MS), app.device_id]);
    const d = (await query('SELECT id, name, last_seen, boot_id, telemetry FROM devices WHERE id = $1', [app.device_id]))[0];
    const lastSeen = d.last_seen ? new Date(d.last_seen).getTime() : null;
    return ok({
      ok: true,
      now: t,
      device: {
        id: d.id, name: d.name, bootId: d.boot_id,
        online: lastSeen !== null && t - lastSeen < ONLINE_WINDOW_MS,
        lastSeenAgoMs: lastSeen === null ? null : t - lastSeen,
      },
      telemetry: d.telemetry ?? null,
    });
  }

  /** POST /api/app/command  {id, cmd, args} → queued for the device (15 s) */
  async function appCommand(authorization, body) {
    const app = await authApp(authorization);
    if (!app) return err(401, 'UNAUTHORIZED');
    const { id, cmd, args, origin } = body || {};
    // Isolation boundary: this relay reaches the PHYSICAL wallbox. A command
    // whose origin is SIM (the app's virtual wallbox) is refused and logged,
    // never queued. A missing origin is treated as REAL (older apps).
    if (origin !== undefined && origin !== 'REAL') {
      log(`[cmd] REJECTED origin=${String(origin).slice(0, 16)} cmd=${String(cmd).slice(0, 32)} device=${app.device_id}`);
      return err(403, 'SIM_ORIGIN_REJECTED');
    }
    if (!CMD_ID.test(id || '') || !APP_COMMANDS.has(cmd)) return err(400, 'BAD_REQUEST');
    if (args !== undefined && (typeof args !== 'object' || JSON.stringify(args).length > 2048)) return err(400, 'BAD_REQUEST');
    const dup = await query('SELECT id FROM commands WHERE id = $1', [id]);
    if (dup.length) return err(409, 'DUPLICATE');
    const t = now();
    await query('INSERT INTO commands (id, device_id, cmd, args, created_at, expires_at) VALUES ($1, $2, $3, $4::jsonb, $5, $6)', [
      id, app.device_id, cmd, args === undefined ? null : JSON.stringify(args), ts(t), ts(t + COMMAND_TTL_MS),
    ]);
    await query('UPDATE devices SET watch_until = $1 WHERE id = $2', [ts(t + WATCH_MS), app.device_id]);
    return ok({ ok: true, id, status: 'pending', expiresAt: t + COMMAND_TTL_MS });
  }

  /** GET /api/app/command?id=… → status of the app's own command */
  async function appCommandStatus(authorization, id) {
    const app = await authApp(authorization);
    if (!app) return err(401, 'UNAUTHORIZED');
    if (!CMD_ID.test(id || '')) return err(400, 'BAD_REQUEST');
    await expireCommands(app.device_id);
    const rows = await query('SELECT id, cmd, status, reason, data FROM commands WHERE id = $1 AND device_id = $2', [id, app.device_id]);
    if (!rows.length) return err(404, 'NOT_FOUND');
    const c = rows[0];
    return ok({ ok: true, id: c.id, cmd: c.cmd, status: c.status, reason: c.reason, data: c.data ?? undefined });
  }

  return { registerDevice, deviceSync, devicePairCode, appPair, appState, appCommand, appCommandStatus, authApp };
}
