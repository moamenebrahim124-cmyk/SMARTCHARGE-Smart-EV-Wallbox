// SmartCharge DEFENSE / DEMO backend on the laptop (started by start_demo.bat).
//
//   node scripts/demo_server.mjs [--port 8787] [--simulate-actions] [--reset]
//
// - Same routes and logic as the cloud backend (lib/router.js), on http://<laptop LAN IP>:8787.
// - Database: in-memory Postgres (pg-mem) SAVED to demo_data/demo_db.json every 5 s and on exit,
//   so the ESP32 registration, the phone pairing and the session history survive a restart.
//   --reset starts empty (old file renamed *.bak).
// - Registration key: DEMO_REGISTRATION_KEY from the environment, else a random key created
//   once and kept in demo_data/registration_key.txt (only valid for this laptop backend).
// - AI: GEMINI_API_KEY (or ANTHROPIC_API_KEY + AGENT_PROVIDER=anthropic) from the ENVIRONMENT only.
//   No key, or no internet at start -> AI OFFLINE (the app shows "AI offline" and uses its Offline AI).
// - Physical actions approved in the app: STOP/PAUSE only (AI can never START/RESUME); default
//   'live' (sent to the wallbox, which checks again); --simulate-actions = never sent.
// Plain HTTP on the local Wi-Fi only (the ESP32 and the app refuse plain HTTP to public hosts).
import { randomBytes } from 'node:crypto';
import { lookup } from 'node:dns/promises';
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { networkInterfaces } from 'node:os';

import { startLocalServer } from './local_server.mjs';

const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const port = Number(arg('--port', process.env.DEMO_PORT || 8787));
const dataDir = new URL('../../demo_data/', import.meta.url);
mkdirSync(dataDir, { recursive: true });
const dataFile = new URL('demo_db.json', dataDir).pathname.replace(/^\/([A-Za-z]:)/, '$1');
if (process.argv.includes('--reset') && existsSync(dataFile)) renameSync(dataFile, `${dataFile}.bak`);

// Registration key (env, else persisted random)
const keyFile = new URL('registration_key.txt', dataDir).pathname.replace(/^\/([A-Za-z]:)/, '$1');
let regKey = process.env.DEMO_REGISTRATION_KEY;
if (!regKey) {
  if (!existsSync(keyFile)) writeFileSync(keyFile, `demo-${randomBytes(12).toString('hex')}\n`);
  regKey = readFileSync(keyFile, 'utf8').trim();
}

// Laptop addresses on private LANs (skip virtual adapters)
export function lanAddresses() {
  const out = [];
  for (const [name, list] of Object.entries(networkInterfaces())) {
    if (/vmware|virtualbox|vethernet|hyper-v|loopback|wsl|docker/i.test(name)) continue;
    for (const a of list ?? []) {
      if (a.family !== 'IPv4' || a.internal) continue;
      if (/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a.address)) out.push({ name, address: a.address });
    }
  }
  return out;
}

async function internetReachable() {
  try {
    await Promise.race([lookup('generativelanguage.googleapis.com'), new Promise((_, r) => setTimeout(() => r(new Error('timeout')), 3000))]);
    const ctl = AbortSignal.timeout(4000);
    await fetch('https://generativelanguage.googleapis.com/', { method: 'HEAD', signal: ctl });
    return true;
  } catch {
    return false;
  }
}

const hasKey = Boolean(process.env.GEMINI_API_KEY || process.env.ANTHROPIC_API_KEY);
const online = hasKey ? await internetReachable() : false;
const env = { ...process.env, REGISTRATION_KEY: regKey };
if (hasKey && !online) {
  delete env.GEMINI_API_KEY;   // start with AI OFFLINE instead of failing request by request
  delete env.ANTHROPIC_API_KEY;
}
const mode = process.argv.includes('--simulate-actions') ? 'simulate' : 'live';
const srv = await startLocalServer({ port, host: '0.0.0.0', env, mode, dataFile });

const ips = lanAddresses();
const ip = ips[0]?.address ?? '<laptop IP>';
const line = '='.repeat(78);
console.log(line);
console.log(' SMARTCHARGE DEMO BACKEND (laptop)');
console.log(line);
console.log(` Listening on port ${port}. Laptop address(es): ${ips.map((a) => `${a.address} (${a.name})`).join(', ') || 'none found - check Wi-Fi'}`);
console.log(` Data file: ${dataFile}${srv.restored ? `  (restored ${srv.restored.rows} rows${srv.restored.failed ? `, ${srv.restored.failed} skipped` : ''})` : '  (new)'}`);
console.log(` AI: ${!hasKey ? 'OFFLINE - no GEMINI_API_KEY in the environment (app uses its Offline AI)'
  : online ? `ONLINE (${srv.model})` : 'OFFLINE - key set but no internet (app uses its Offline AI)'}`);
console.log(` Approved AI actions: ${mode === 'live' ? 'LIVE - STOP/PAUSE are sent to the wallbox (it re-checks)' : 'SIMULATE - never sent'}`);
console.log(line);
console.log(' APP (phone on the SAME Wi-Fi):  Settings > Connection > Internet (cloud)');
console.log(`   Backend address:  http://${ip}:${port}`);
console.log('   Then PAIR with the 8-digit code shown on the wallbox (serial: cloud pair).');
console.log(' ESP32 (once, USB):  python firmware\\tools\\provision_demo.py');
console.log(`   or serial console:  cloud provision http://${ip}:${port} ${regKey}`);
console.log(` Check in a browser:  http://${ip}:${port}/api/health`);
console.log(line);
console.log(' Leave this window open during the demo. Ctrl+C stops the backend (data is saved).');

const stop = async () => { console.log('\nsaving and stopping...'); await srv.close(); process.exit(0); };
process.on('SIGINT', stop);
process.on('SIGTERM', stop);
