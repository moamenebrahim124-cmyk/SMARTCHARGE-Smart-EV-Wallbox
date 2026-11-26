// Monthly household consumption forecast (Run 3, Phase F2) — backend only, not on the ESP32.
//
// Port of edge_ai/training/train_forecast.py::predict (golden vectors in
// test/forecast_vectors.json). Scale-free: each remaining day is predicted from
// the household's own recent level × a day-of-week factor, so the same code takes
// the project's own REAL data later (retrain → regenerate forecast_model.js).
//
// It returns kWh only. The tier (and whether a tier boundary is crossed) is
// computed in the app with the existing tariff module (ElectricityTariff), so
// there is one tariff implementation. Reads no device state, writes nothing.
import { FORECAST_MODEL } from './forecast_model.js';
import { monthlyBill } from './tariff.js';

const ok = (body) => ({ status: 200, body: { ok: true, ...body } });
const err = (status, reason, extra = {}) => ({ status, body: { ok: false, reason, ...extra } });

export const FORECAST_SOURCES = ['REAL', 'SIM', 'MANUAL'];

const daysInMonth = (y, m) => new Date(Date.UTC(y, m, 0)).getUTCDate();
// Python calendar.weekday: Monday = 0.
const weekday = (y, m, d) => (new Date(Date.UTC(y, m - 1, d)).getUTCDay() + 6) % 7;

function level(vals, dows, model) {
  const w = model.level_window ?? 7;
  const n = w <= 0 ? vals.length : Math.min(vals.length, w);
  let s = 0;
  for (let k = vals.length - n; k < vals.length; k++) s += vals[k] / model.dow_factor[dows[k]];
  return s / n;
}

/** Month-end kWh from the observed daily kWh of the month so far (1 <= days < days in month). */
export function predictMonthEnd(daily, year, month, model = FORECAST_MODEL) {
  const k = daily.length;
  const ndays = daysInMonth(year, month);
  const dows = Array.from({ length: ndays }, (_, j) => weekday(year, month, j + 1));
  const L = level(daily, dows.slice(0, k), model);
  const tr = model.trend[month - 1];
  let rest = 0;
  for (let j = k; j < ndays; j++) rest += L * model.dow_factor[dows[j]] * (1 + (tr * (j - k + 1)) / 30);
  const mtd = daily.reduce((a, b) => a + b, 0);
  const pred = mtd + rest;
  const q = model.rel_err_quantiles?.[String(Math.min(k, 28))];
  const lo = q ? pred * (1 + q[0]) : pred;
  const hi = q ? pred * (1 + q[1]) : pred;
  return { mtd_kwh: mtd, days_elapsed: k, days_in_month: ndays, predicted_kwh: pred, low_kwh: Math.max(mtd, lo), high_kwh: Math.max(mtd, hi) };
}

/**
 * POST /api/app/forecast
 *   { year, month, dailyKwh: [d1..dk] }  or  { year, month, mtdKwh, daysElapsed }
 *   source: REAL | SIM | MANUAL (label passed through; default MANUAL)
 */
export function forecastHandler(body) {
  const year = Number(body?.year);
  const month = Number(body?.month);
  if (!Number.isInteger(year) || year < 2000 || year > 2100 || !Number.isInteger(month) || month < 1 || month > 12) {
    return err(400, 'BAD_DATE');
  }
  const ndays = daysInMonth(year, month);
  let daily;
  if (Array.isArray(body?.dailyKwh)) {
    daily = body.dailyKwh;
    if (!daily.every((x) => typeof x === 'number' && Number.isFinite(x) && x >= 0 && x <= 500)) return err(400, 'BAD_DAILY_KWH');
  } else {
    const mtd = body?.mtdKwh, k = body?.daysElapsed;
    if (typeof mtd !== 'number' || !Number.isFinite(mtd) || mtd < 0 || mtd > 15000 || !Number.isInteger(k)) return err(400, 'BAD_MTD');
    daily = Array(k).fill(k > 0 ? mtd / k : 0);
  }
  if (daily.length < 1 || daily.length >= ndays) return err(400, 'BAD_DAYS_ELAPSED', { daysInMonth: ndays });
  const source = FORECAST_SOURCES.includes(body?.source) ? body.source : 'MANUAL';
  const f = predictMonthEnd(daily, year, month);
  return ok({
    forecast: {
      ...f,
      year, month, inputSource: source,
      model: FORECAST_MODEL.version,
      labels: [...FORECAST_MODEL.labels],
      note: 'Approximate (≈) household kWh; the bill below uses the Egyptian tariff valid in that month (Run 7).',
      // Run 7: ≈ month-end bill for the predicted kWh (tariff valid in that month + ≈ fixed charges).
      bill: { ...monthlyBill(`${year}-${String(month).padStart(2, '0')}`, Math.round(f.predicted_kwh * 10) / 10), approx: true },
    },
  });
}
