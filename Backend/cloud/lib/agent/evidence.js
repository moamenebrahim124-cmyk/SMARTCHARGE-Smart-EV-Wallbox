// Deterministic evidence + claim guard for agent replies.
//
// The model is told to label every number, but a prompt is not a guarantee.
// This module derives, from the tool calls that actually ran, WHERE the data
// behind a reply came from, and returns it next to the reply so the app can
// show it (never parsed from the model's text):
//
//   REAL          measured by the wallbox, current channel calibrated against a reference
//   UNVERIFIED    measured by the wallbox, current channel NOT calibrated (nominal CT scale)
//   SIMULATED     simulated meter, Simulator, or Digital Twin result
//   USER_ENTERED  typed by the user (profile, tariff, battery %, capacity, departure)
//   ESTIMATE      computed from other values (history averages, forecasts)
//   UNKNOWN       no usable data (offline / stale / missing)
//
// It also guards one claim the hardware can never support: the vehicle's
// battery state of charge. The wallbox has no control pilot / vehicle link, so
// any battery percentage in a reply that the user did not state themself is
// flagged and a correction is appended.

export const PROVENANCE = Object.freeze(['REAL', 'UNVERIFIED', 'SIMULATED', 'USER_ENTERED', 'ESTIMATE', 'UNKNOWN']);

const measured = (p) => (PROVENANCE.includes(p) ? p : 'UNKNOWN');

/** One evidence item per successful data-bearing tool call (deduplicated by source). */
export function buildEvidence(toolCalls) {
  const items = [];
  const add = (source, label, provenance, extra = {}) => {
    if (items.some((i) => i.source === source && i.provenance === provenance)) return;
    items.push({ source, label, provenance, ...extra });
  };
  for (const t of Array.isArray(toolCalls) ? toolCalls : []) {
    if (!t?.ok) continue;
    const o = t.output ?? {};
    switch (t.name) {
      case 'get_wallbox_status': {
        const fresh = o.freshness ?? 'UNKNOWN';
        const p = fresh === 'OFFLINE' || fresh === 'UNKNOWN' ? 'UNKNOWN' : measured(o.measurementProvenance);
        add('WALLBOX_TELEMETRY', 'Wallbox measurements', p, { freshness: fresh });
        break;
      }
      case 'get_sensor_health':
        add('WALLBOX_SENSORS', 'Sensor status (software-reported)', measured(o.provenance), { freshness: o.freshness ?? 'UNKNOWN' });
        break;
      case 'get_recent_telemetry':
      case 'get_energy_history':
        add('RECORDED_TELEMETRY', 'Recorded telemetry', measured(o.provenance));
        break;
      case 'diagnose_fault':
        add('DIAGNOSIS', 'Rule-based diagnosis of telemetry', measured(o.telemetry?.provenance));
        break;
      case 'get_tariff_configuration':
        add('PROFILE', 'Your profile (tariff, window, vehicle)', o.configured === false ? 'UNKNOWN' : 'USER_ENTERED');
        break;
      case 'simulate_charging_plan':
      case 'compare_charging_strategies':
        add('DIGITAL_TWIN', 'Digital Twin simulation', 'SIMULATED');
        break;
      case 'create_charging_mission':
        add('DIGITAL_TWIN', 'Digital Twin simulation', 'SIMULATED');
        add('MISSION_INPUTS', 'Mission inputs you gave', 'USER_ENTERED');
        break;
      default:
        break;
    }
  }
  return items;
}

// Battery / state-of-charge words (English + Arabic) and a percentage nearby.
const SOC_WORDS = /(battery|batt\.?|state of charge|\bsoc\b|charged to|charge level|range|بطارية|البطارية|نسبة الشحن|الشحن)/i;
const PCT = /(\d{1,3}(?:[.,]\d+)?)\s*(?:%|٪|percent|في المائة|بالمائة)/gi;
const WINDOW = 60;

const norm = (s) => String(s ?? '').replace(/[٠-٩]/g, (d) => String('٠١٢٣٤٥٦٧٨٩'.indexOf(d)));

/** Percentages the user stated anywhere in their own messages / mission spec. */
function userPercents(userTexts) {
  const set = new Set();
  for (const t of userTexts) {
    for (const m of norm(t).matchAll(PCT)) set.add(Number(m[1].replace(',', '.')));
    for (const m of norm(t).matchAll(/\b(\d{1,3})\b/g)) set.add(Number(m[1])); // "from 20 to 80"
  }
  return set;
}

/**
 * Flags battery percentages in the reply that the user never stated.
 * @returns {{ok: boolean, flagged: number[], note: string|null}}
 */
export function socClaimGuard(reply, userTexts = []) {
  const text = norm(reply);
  const allowed = userPercents(userTexts);
  const flagged = [];
  for (const m of text.matchAll(PCT)) {
    const v = Number(m[1].replace(',', '.'));
    const ctx = text.slice(Math.max(0, m.index - WINDOW), m.index + m[0].length + WINDOW);
    if (!SOC_WORDS.test(ctx)) continue; // e.g. "power factor 98 %", "60 % of the cost"
    if (allowed.has(v)) continue;
    flagged.push(v);
  }
  if (!flagged.length) return { ok: true, flagged, note: null };
  const ar = /[؀-ۿ]/.test(reply);
  const note = ar
    ? 'ملاحظة: الشاحن لا يستطيع قراءة نسبة بطارية السيارة. أي نسبة بطارية لم تكتبها أنت هي تقدير وليست قياساً.'
    : "Note: the wallbox cannot read your car's battery level. Any battery percentage above that you did not give yourself is an estimate, not a measurement.";
  return { ok: false, flagged, note };
}

/** Applies the guard and attaches evidence. Pure: returns a new body fragment. */
export function annotateReply({ reply, toolCalls, userTexts }) {
  const evidence = buildEvidence(toolCalls);
  const guard = socClaimGuard(reply, userTexts);
  return {
    reply: guard.ok ? reply : `${reply}\n\n${guard.note}`,
    evidence,
    claimGuard: { socClaimsFlagged: guard.flagged },
  };
}
