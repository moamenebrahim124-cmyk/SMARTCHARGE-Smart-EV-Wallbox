// Normalises the latest protocol-v1 telemetry frame stored for a device and
// labels every value with where it comes from and how fresh it is.
//
// Freshness: LIVE (synced within ONLINE_WINDOW_MS) | STALE (older) |
//            OFFLINE (never synced / no frame) | UNKNOWN (no timestamp).
// Provenance of electrical values: REAL | SIMULATED | UNVERIFIED (REAL meter,
// current channel not calibrated against a reference) | UNKNOWN.
//
// Nothing here invents a value: a field the frame does not carry is null.

// Per-channel sensor states (firmware ChannelValidity.h). Valid = OK | NO_AC | NO_LOAD.
export const CHANNEL_STATES = Object.freeze([
  'OK', 'NO_AC', 'NO_LOAD', 'STARTING', 'NOT_CALIBRATED', 'FLAT_SIGNAL', 'FLAT_AT_RAIL',
  'MIDPOINT_OUT_OF_RANGE', 'CLIPPING', 'FREQ_OUT_OF_RANGE', 'SENSOR_ERROR',
]);
export const VALID_CHANNEL_STATES = Object.freeze(['OK', 'NO_AC', 'NO_LOAD']);
export const CAL_SOURCES = Object.freeze(['REFERENCE', 'REFERENCE_UNVERIFIED', 'NOMINAL', 'NONE', 'SIMULATED']);

function channelDetail(d) {
  if (!d || typeof d !== 'object') return null;
  const n = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const state = CHANNEL_STATES.includes(d.state) ? d.state : 'UNKNOWN';
  return {
    state,
    valid: VALID_CHANNEL_STATES.includes(state),
    fault: d.fault === true,
    meanMv: n(d.meanMv),
    acRmsMv: n(d.acRmsMv),
    factor: n(d.factor),
    cal: CAL_SOURCES.includes(d.cal) ? d.cal : null,
    model: typeof d.model === 'string' ? d.model : null,
    nominalAPerV: n(d.nominalAPerV),
    noiseCutoffA: n(d.noiseCutoffA),
    noAcBelowV: n(d.noAcBelowV),
  };
}

export const ONLINE_WINDOW_MS = 25000;
/** Older than this, a frame is not used for monitoring decisions at all. */
export const STALE_LIMIT_MS = 120000;

const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const str = (v) => (typeof v === 'string' ? v : null);
const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});

/**
 * @param {{last_seen?: string|Date|null, telemetry?: object|null}} row  devices row
 * @param {number} now epoch ms
 */
export function assessTelemetry(row, now) {
  const t = row?.telemetry && typeof row.telemetry === 'object' ? row.telemetry : null;
  const lastSeen = row?.last_seen ? new Date(row.last_seen).getTime() : null;
  const ageMs = lastSeen === null ? null : Math.max(0, now - lastSeen);
  let freshness;
  if (!t || lastSeen === null) freshness = t ? 'UNKNOWN' : 'OFFLINE';
  else if (ageMs < ONLINE_WINDOW_MS) freshness = 'LIVE';
  else freshness = 'STALE';

  const device = obj(t?.device);
  const hw = obj(device.hw);
  const charging = obj(t?.charging);
  const meas = obj(t?.measurements);
  const sensors = obj(t?.sensors);
  const power = obj(t?.power);
  const lm = obj(t?.loadManagement);
  const config = obj(device.config);
  const session = t?.session && typeof t.session === 'object' ? t.session : null;

  const meterSource = str(hw.measurement) ?? str(device.source);
  let measurementProvenance = 'UNKNOWN';
  if (meterSource === 'SIMULATED') measurementProvenance = 'SIMULATED';
  else if (meterSource === 'REAL') measurementProvenance = hw.currentCal === 'REFERENCE' ? 'REAL' : 'UNVERIFIED';

  const houseCurrentA = num(lm.houseCurrentA);
  const houseSource = str(lm.source);

  return {
    freshness,
    ageMs,
    usable: freshness === 'LIVE' || (freshness === 'STALE' && ageMs !== null && ageMs < STALE_LIMIT_MS),
    deviceId: str(device.id),
    bootId: str(device.bootId),
    firmware: str(device.fw),
    demoMode: device.demo === true,
    state: str(charging.state),
    contactor: str(charging.contactor),
    rfid: str(charging.rfid),
    faults: Array.isArray(charging.faults) ? charging.faults.filter((f) => typeof f === 'string') : [],
    gridAvailable: typeof power.grid === 'boolean' ? power.grid : null,
    // false when the wallbox has no voltage sensor: grid presence is not measured (gridAvailable = null).
    gridMeasured: power.gridMeasured === false ? false : (typeof power.grid === 'boolean' ? true : null),
    backupActive: typeof power.backup === 'boolean' ? power.backup : null,
    sensors: {
      voltage: str(sensors.voltage),
      current: str(sensors.current),
      invalidReason: str(sensors.invalidReason),
      // Firmware >= 1.6.0 (2026-11-17): per-channel state; null for older firmware.
      powerValid: typeof sensors.powerValid === 'boolean' ? sensors.powerValid : null,
      voltageDetail: channelDetail(obj(sensors.detail).voltage),
      currentDetail: channelDetail(obj(sensors.detail).current),
    },
    hardware: {
      measurement: meterSource,
      contactor: str(hw.contactor),
      relay: str(hw.relay),
      // Firmware >= 1.7.0: actual coil-driver pin level (software-reported, not a
      // contactor measurement) and why it is OFF; null for older firmware.
      relayOutput: str(hw.relayOutput),
      relayBlock: str(hw.relayBlock),
      // fw 1.7.0: ZMPT101B | NOT_INSTALLED | SIMULATED. NOT_INSTALLED → voltage, grid, power and energy are unavailable.
      voltageSensor: str(hw.voltageSensor),
      rfid: str(hw.rfid),
      currentCalibration: str(hw.currentCal),
    },
    measurementProvenance,
    measurements: {
      voltageV: num(meas.voltageV),
      currentA: num(meas.currentA),
      powerW: num(meas.powerW),
      energyWh: num(meas.energyWh),
      frequencyHz: num(meas.frequencyHz),
      powerFactor: num(meas.powerFactor),
    },
    config: { currentLimitA: num(config.currentLimitA), autoStopWh: num(config.autoStopWh), ct: str(config.ct) },
    loadManagement: {
      state: str(lm.state),
      houseCurrentA,
      houseLimitA: num(lm.limitA),
      source: houseSource,
      pausedByLoadManager: lm.pausedByLM === true,
      reason: str(lm.reason),
      // House-load constraints are only used when a real CT measured them.
      realDataAvailable: houseSource === 'CT' && houseCurrentA !== null,
    },
    session: session
      ? {
        id: str(session.id),
        energyWh: num(session.energyWh),
        durationS: num(session.durationS),
        startEpochS: num(session.start),
        status: str(session.status),
      }
      : null,
    frameEpochS: num(t?.ts),
  };
}
