// Per-channel sensor contract (firmware 1.6.0, 2026-11-17): backend side of F1/F2.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { diagnose } from '../lib/diagnosis.js';
import { assessTelemetry, CHANNEL_STATES, VALID_CHANNEL_STATES } from '../lib/telemetry.js';
import { frame, T0 } from './fixtures.js';

const row = (t) => ({ last_seen: new Date(T0), telemetry: t });

test('per-channel detail is normalised; one invalid channel keeps the other', () => {
  const f = frame({
    sensors: {
      voltage: 'OK', current: 'INVALID', invalidReason: 'I_car FLAT_AT_RAIL', powerValid: false,
      detail: {
        voltage: { state: 'OK', valid: true, fault: false, factor: 869.1, cal: 'REFERENCE_UNVERIFIED', noAcBelowV: 100 },
        current: { state: 'FLAT_AT_RAIL', valid: false, fault: true, model: 'SCT-013-100', nominalAPerV: 100, noiseCutoffA: 0.4, cal: 'NOMINAL' },
      },
    },
    measurements: { voltageV: 228.1, currentA: null, powerW: null, energyWh: 0, frequencyHz: 50, powerFactor: null },
  });
  const a = assessTelemetry(row(f), T0 + 1000);
  assert.equal(a.sensors.voltage, 'OK');
  assert.equal(a.sensors.current, 'INVALID');
  assert.equal(a.sensors.powerValid, false);
  assert.equal(a.sensors.voltageDetail.valid, true);
  assert.equal(a.sensors.currentDetail.state, 'FLAT_AT_RAIL');
  assert.equal(a.sensors.currentDetail.valid, false);
  assert.equal(a.sensors.currentDetail.model, 'SCT-013-100');
  assert.equal(a.measurements.voltageV, 228.1, 'voltage still reported');
  assert.equal(a.measurements.currentA, null);

  const d = diagnose(a);
  const codes = d.findings.map((x) => x.code);
  assert.ok(codes.includes('CURRENT_SENSOR_DISCONNECTED'));
  assert.ok(codes.includes('VOLTAGE_CALIBRATION_UNVERIFIED'));
  assert.ok(!codes.includes('VOLTAGE_WINDOW_INVALID'), 'the healthy voltage channel is not blamed');
});

test('NO_AC / NO_LOAD are valid; unknown states are not trusted', () => {
  const f = frame({ sensors: { voltage: 'OK', current: 'OK', detail: { voltage: { state: 'NO_AC' }, current: { state: 'BOGUS' } } } });
  const a = assessTelemetry(row(f), T0 + 1000);
  assert.equal(a.sensors.voltageDetail.valid, true);
  assert.equal(a.sensors.currentDetail.state, 'UNKNOWN');
  assert.equal(a.sensors.currentDetail.valid, false);
  assert.deepEqual(VALID_CHANNEL_STATES, ['OK', 'NO_AC', 'NO_LOAD']);
  assert.ok(CHANNEL_STATES.includes('MIDPOINT_OUT_OF_RANGE') && CHANNEL_STATES.includes('FLAT_AT_RAIL'));
});

test('older firmware (no detail) still works', () => {
  const a = assessTelemetry(row(frame()), T0 + 1000);
  assert.equal(a.sensors.voltageDetail, null);
  assert.equal(a.sensors.currentDetail, null);
  assert.equal(a.sensors.powerValid, null);
});
