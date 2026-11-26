// Vercel Node.js function glue: database connection, JSON in/out, errors.
import { neon } from '@neondatabase/serverless';
import { createApi } from './core.js';

let api;
export function getApi() {
  if (!api) {
    const sql = neon(process.env.DATABASE_URL);
    const query = (text, params = []) => (typeof sql.query === 'function' ? sql.query(text, params) : sql(text, params));
    api = createApi({ query, env: process.env });
  }
  return api;
}

export const clientIp = (req) => String(req.headers['x-forwarded-for'] || '').split(',')[0].trim() || 'unknown';

export function handle(method, fn) {
  return async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== method) return res.status(405).json({ ok: false, reason: 'METHOD_NOT_ALLOWED' });
    try {
      const body = typeof req.body === 'string' ? JSON.parse(req.body || '{}') : req.body || {};
      const r = await fn(req, body);
      return res.status(r.status).json(r.body);
    } catch (e) {
      console.error(e);
      return res.status(500).json({ ok: false, reason: 'SERVER_ERROR' });
    }
  };
}
