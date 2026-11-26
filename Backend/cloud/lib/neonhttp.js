// Minimal Neon HTTP SQL client (no dependencies): one parameterized query per
// POST to https://api.<region-host>/sql — the same endpoint and headers the
// official @neondatabase/serverless driver uses — with type conversion for the
// column types this backend reads.
const TYPES = {
  16: 'bool', 20: 'int', 21: 'int', 23: 'int', 700: 'float', 701: 'float', 1700: 'float',
  114: 'json', 3802: 'json', 1114: 'ts', 1184: 'ts',
};

export function convert(value, oid) {
  if (value === null || value === undefined) return null;
  switch (TYPES[oid]) {
    case 'bool': return value === 't' || value === 'true';
    case 'int': return parseInt(value, 10);
    case 'float': return Number(value);
    case 'json': return JSON.parse(value);
    case 'ts': return new Date(value.replace(' ', 'T').replace(/([+-]\d\d)$/, '$1:00')).toISOString();
    default: return value;
  }
}

export function neonHttp(connectionString, fetchFn = globalThis.fetch) {
  const host = new URL(connectionString.replace(/^postgres(ql)?:/, 'http:')).hostname;
  const endpoint = `https://${host.replace(/^[^.]+\./, 'api.')}/sql`;
  return async function query(text, params = []) {
    const res = await fetchFn(endpoint, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Neon-Connection-String': connectionString,
        'Neon-Raw-Text-Output': 'true',
        'Neon-Array-Mode': 'true',
      },
      body: JSON.stringify({
        query: text,
        params: params.map((p) => (p === null || p === undefined ? null : typeof p === 'object' ? JSON.stringify(p) : String(p))),
      }),
    });
    if (!res.ok) throw new Error(`database HTTP ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const r = await res.json();
    const fields = r.fields || [];
    return (r.rows || []).map((row) => Object.fromEntries(fields.map((f, i) => [f.name, convert(row[i], f.dataTypeID)])));
  };
}
