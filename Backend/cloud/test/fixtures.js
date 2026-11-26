// Shared test fixtures (not a test file).
export const T0 = Date.UTC(2026, 9, 24, 20, 0, 0); // 20:00 UTC = 23:00 local at +180

/** A realistic protocol-v1 telemetry frame from a REAL, calibrated meter. */
export function frame(over = {}) {
  return {
    v: 1, type: 'telemetry', seq: 1, ts: Math.floor(T0 / 1000),
    device: { id: 'WB-001', name: 'Garage', fw: '1.4.0', bootId: 'abcd1234', source: 'REAL', hw: { measurement: 'REAL', contactor: 'SIMULATED', relay: 'GPIO12', rfid: 'MFRC522', currentCal: 'REFERENCE' }, config: { currentLimitA: 16, autoStopWh: 0, ct: 'SCT-013-030' } },
    power: { grid: true, backup: false },
    charging: { state: 'CHARGING', contactor: 'CLOSED', rfid: 'AUTHENTICATED', faults: [] },
    sensors: { voltage: 'OK', current: 'OK' },
    measurements: { voltageV: 230, currentA: 10, powerW: 2300, energyWh: 1200, frequencyHz: 50, powerFactor: 0.99 },
    loadManagement: { state: 'UNAVAILABLE', limitA: 40, source: 'CT' },
    session: { id: 'S1', energyWh: 1200, durationS: 1800, start: Math.floor(T0 / 1000) - 1800 },
    ...over,
  };
}
