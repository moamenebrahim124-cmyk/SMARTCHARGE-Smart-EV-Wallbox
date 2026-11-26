// Welded-contactor fault (firmware CONTACTOR_WELDED, 2026-11-17): the backend
// stores it with the frame, explains it and never suggests a remote clear.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { diagnose } from '../lib/diagnosis.js';
import { assessTelemetry } from '../lib/telemetry.js';
import { frame, T0 } from './fixtures.js';

const row = (t) => ({ last_seen: new Date(T0), telemetry: t });

test('CONTACTOR_WELDED is kept, explained and requires hardware inspection', () => {
  const f = frame({
    charging: { state: 'FAULT', contactor: 'OPEN', faults: ['CONTACTOR_WELDED'] },
    measurements: { voltageV: 225, currentA: 9.8, powerW: 2100, energyWh: 0, frequencyHz: 50, powerFactor: 0.95 },
  });
  const a = assessTelemetry(row(f), T0 + 1000);
  assert.deepEqual(a.faults, ['CONTACTOR_WELDED']);
  const d = diagnose(a);
  const w = d.findings.find((x) => x.code === 'CONTACTOR_WELDED');
  assert.ok(w, 'finding present');
  assert.match(JSON.stringify(w), /welded/i);
  assert.match(JSON.stringify(w), /HARDWARE_INSPECTION_REQUIRED/);
  assert.match(JSON.stringify(w), /Do not clear the fault remotely/);
});

test('unknown fault names are still passed through as text, never dropped', () => {
  const a = assessTelemetry(row(frame({ charging: { state: 'FAULT', contactor: 'OPEN', faults: ['FUTURE_FAULT', 42] } })), T0 + 1000);
  assert.deepEqual(a.faults, ['FUTURE_FAULT']);
});
