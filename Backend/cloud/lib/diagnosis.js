// Deterministic fault diagnosis over software-reported data.
//
// Classifications:
//   CONFIRMED_FAULT               — the ESP32 itself reports the fault.
//   PROBABLE_CAUSE                — the data points to a cause, not proven.
//   INSUFFICIENT_EVIDENCE         — the data cannot decide.
//   HARDWARE_INSPECTION_REQUIRED  — only a physical check can confirm.
//
// A clean result never means "hardware healthy": software telemetry cannot
// prove that a sensor, contactor or protection circuit works.

const NO_LOAD_A = 0.5; // current above this with the contactor open is suspicious
const LOW_CURRENT_A = 0.2;

const FAULT_TEXT = {
  VOLTAGE_SENSOR: 'Voltage sensor (ZMPT101B channel) reported faulty by the ESP32.',
  CURRENT_SENSOR: 'Current sensor (SCT-013 channel) reported faulty by the ESP32.',
  INVALID_MEASUREMENT: 'The ESP32 rejected its own measurement window as invalid.',
  CONTACTOR: 'Contactor command and feedback disagree (contactor fault).',
  OVERCURRENT: 'Current exceeded the configured limit; the ESP32 opened the contactor.',
  VOLTAGE_OUT_OF_RANGE: 'Mains voltage outside the allowed range.',
  FREQUENCY_OUT_OF_RANGE: 'Mains frequency outside the allowed range.',
  RFID_READER: 'RFID reader not responding.',
  CONTACTOR_WELDED: 'Current above 4 A for 5 s while the contactor was commanded OPEN (possible welded contactor).',
};
const INSPECT = new Set(['CONTACTOR', 'CONTACTOR_WELDED', 'OVERCURRENT', 'VOLTAGE_SENSOR', 'CURRENT_SENSOR']);

/**
 * @param {ReturnType<import('./telemetry.js').assessTelemetry>} a
 * @param {Array<{at:number, kind:string, from?:string, to?:string, detail?:string}>} events  recent state changes, newest first
 */
export function diagnose(a, events = []) {
  const findings = [];
  const add = (classification, code, summary, evidence, nextSteps, confidence) =>
    findings.push({ classification, code, summary, evidence, nextSteps, confidence });

  if (a.freshness === 'OFFLINE') {
    add('INSUFFICIENT_EVIDENCE', 'NO_TELEMETRY', 'No telemetry from the wallbox has been received.',
      ['No frame stored for this device.'], ['Check that the ESP32 is powered and on Wi-Fi (TFT / serial `cloud status`).'], 'high');
    return summarise(findings, a);
  }
  if (a.freshness !== 'LIVE') {
    add('INSUFFICIENT_EVIDENCE', 'STALE_TELEMETRY', 'Wallbox data is stale; current state is unknown.',
      [`Last sync ${a.ageMs === null ? 'unknown' : Math.round(a.ageMs / 1000) + ' s'} ago.`],
      ['Charging (if any) continues under local ESP32 control.', 'Check the wallbox Wi-Fi connection.'], 'high');
  }

  for (const f of a.faults) {
    add(INSPECT.has(f) ? 'HARDWARE_INSPECTION_REQUIRED' : 'CONFIRMED_FAULT', f, FAULT_TEXT[f] ?? `Fault ${f} reported.`,
      [`ESP32 reports fault ${f}.`],
      INSPECT.has(f)
        ? ['Do not clear the fault remotely until the hardware has been inspected by a qualified person.']
        : ['Check the reported subsystem, then clear the fault at the wallbox.'],
      'high');
  }

  if (a.gridAvailable === false) {
    add('CONFIRMED_FAULT', 'GRID_UNAVAILABLE', 'Household AC is not present at the wallbox; charging is blocked.',
      ['power.grid = false', a.backupActive ? 'Electronics on backup supply.' : 'Backup not active.'],
      ['Check the breaker / mains supply. Charging will not restart automatically.'], 'high');
  }

  // Per-channel detail (firmware >= 1.6.0): a disconnected sensor is named as such.
  for (const [ch, d] of Object.entries({ voltage: a.sensors.voltageDetail, current: a.sensors.currentDetail })) {
    if (d && d.state === 'FLAT_AT_RAIL') {
      add('PROBABLE_CAUSE', `${ch.toUpperCase()}_SENSOR_DISCONNECTED`, `The ${ch} sensor signal is flat at an ADC rail (likely disconnected or shorted).`,
        [`sensors.detail.${ch}.state = FLAT_AT_RAIL`], ['With mains OFF, check the sensor plug, bias divider and wiring to the ESP32 pin.'], 'medium');
    }
  }
  const vd = a.sensors.voltageDetail;
  if (vd && vd.cal === 'REFERENCE_UNVERIFIED') {
    add('INSUFFICIENT_EVIDENCE', 'VOLTAGE_CALIBRATION_UNVERIFIED', 'The voltage factor was stored by older firmware and is pending physical verification.',
      ['sensors.detail.voltage.cal = REFERENCE_UNVERIFIED'], ['Recalibrate with a True-RMS reference (guarded `cal v`).'], 'medium');
  }
  for (const [ch, st] of Object.entries({ voltage: a.sensors.voltage, current: a.sensors.current })) {
    const det = ch === 'voltage' ? a.sensors.voltageDetail : a.sensors.currentDetail;
    if (det && det.state === 'FLAT_AT_RAIL') continue;
    if (st === 'INVALID') {
      add('PROBABLE_CAUSE', `${ch.toUpperCase()}_WINDOW_INVALID`, `The ${ch} measurement window was rejected.`,
        [`sensors.${ch} = INVALID${a.sensors.invalidReason ? ` (${a.sensors.invalidReason})` : ''}`],
        ['Check the sensor connection and signal conditioning.'], 'medium');
    }
  }

  if (a.measurementProvenance === 'SIMULATED') {
    add('INSUFFICIENT_EVIDENCE', 'SIMULATED_METER', 'Electrical values come from a simulated meter, not real sensors.',
      ['device.hw.measurement = SIMULATED'], ['Electrical diagnosis is not possible with simulated values.'], 'high');
  } else if (a.measurementProvenance === 'UNVERIFIED') {
    add('INSUFFICIENT_EVIDENCE', 'CURRENT_UNCALIBRATED', 'The current channel is not calibrated against a reference meter.',
      [`device.hw.currentCal = ${a.hardware.currentCalibration ?? 'not reported'}`],
      ['Calibrate the CT against a reference meter (serial `cal`).'], 'high');
  }

  const I = a.measurements.currentA;
  const contactorReal = a.hardware.contactor === 'REAL';
  if (a.contactor === 'OPEN' && I !== null && I > NO_LOAD_A && a.measurementProvenance !== 'SIMULATED') {
    add(contactorReal ? 'HARDWARE_INSPECTION_REQUIRED' : 'INSUFFICIENT_EVIDENCE', 'CURRENT_WITH_CONTACTOR_OPEN',
      `Current ${I.toFixed(2)} A measured while the contactor is commanded OPEN.`,
      [`contactor = OPEN`, `currentA = ${I}`, `hw.contactor = ${a.hardware.contactor ?? 'unknown'}`],
      contactorReal
        ? ['Possible welded contactor or CT offset — inspect with the supply isolated.', 'Check the CT zero offset with no load.']
        : ['The contactor is not wired (relay only); likely CT offset/noise. Check zero offset with no conductor through the CT.'],
      contactorReal ? 'medium' : 'low');
  }
  if (a.state === 'CHARGING' && a.contactor === 'CLOSED' && I !== null && I < LOW_CURRENT_A && a.measurementProvenance !== 'SIMULATED') {
    add('PROBABLE_CAUSE', 'NO_CURRENT_WHILE_CHARGING', 'Contactor closed but almost no current flows.',
      [`currentA = ${I}`],
      ['The vehicle may have finished or paused charging.', contactorReal ? 'If the vehicle expects charge, inspect the contactor and outlet.' : 'Contactor is not wired on this build — no current is expected.'],
      'medium');
  }
  if (a.loadManagement.pausedByLoadManager) {
    add(a.loadManagement.source === 'CT' ? 'CONFIRMED_FAULT' : 'INSUFFICIENT_EVIDENCE', 'PAUSED_BY_LOAD_MANAGER',
      'Charging is paused by house load management.',
      [`loadManagement.reason = ${a.loadManagement.reason ?? '—'}`, `source = ${a.loadManagement.source ?? 'unknown'}`],
      ['Reduce other household load; charging resumes when house current falls below the resume threshold.'],
      a.loadManagement.source === 'CT' ? 'high' : 'low');
  }

  // Why did charging stop? From recorded state changes.
  const stop = events.find((e) => e.kind === 'STATE' && e.from === 'CHARGING');
  if (stop) {
    add(stop.to === 'FAULT' || stop.to === 'GRID_OFF' ? 'CONFIRMED_FAULT' : 'PROBABLE_CAUSE', 'LAST_STOP',
      `Charging last left CHARGING → ${stop.to} at ${new Date(stop.at).toISOString()}.`,
      [stop.detail ? `Detail: ${stop.detail}` : 'Recorded from telemetry state changes.'],
      stop.to === 'PAUSED' ? ['Paused by the user, the load manager, or the vehicle stopped drawing current.'] : [],
      'medium');
  }
  return summarise(findings, a);
}

function summarise(findings, a) {
  return {
    label: 'DIAGNOSIS',
    basis: `Software-reported telemetry (${a.freshness}${a.ageMs !== null ? `, ${Math.round(a.ageMs / 1000)} s old` : ''}).`,
    findings,
    disclaimer: findings.length
      ? 'Findings are based on software-reported data only.'
      : 'No fault detected in the software-reported data. This does not verify the physical sensors, contactor or protection circuits.',
  };
}
