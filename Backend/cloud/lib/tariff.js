// Egyptian residential tariff (Run 7) — pure computation, mirror of
// smartcharge/lib/models/tariff_versions.dart and edge_ai/training/egypt_tariff.py.
//
// Segmented rule: <= 100 kWh: 0-50 @b1, 51-100 @b2; 101-650 kWh: progressive
// from 0 kWh (0-200 @b3, 201-350 @b4, 351-650 @b5); 651-1000 kWh: ALL kWh @b6;
// > 1000 kWh: ALL kWh @b7.
//   PRE_AUG_2026   before 2026-08-01; reproduces the user's July 2026 bill
//                  (352 kWh -> 426.4 EGP + 35.6 fixed = 462.0 EGP)
//   CURRENT_APPROX from 2026-08-01 (current, ≈ Approx.)
export const APPROX_LABEL = '≈ Approx.';
export const PRE_AUG_2026 = [0.68, 0.78, 0.95, 1.55, 1.95, 2.10, 2.58];
export const CURRENT_APPROX = [0.68, 0.87, 1.00, 1.73, 2.18, 2.35, 2.89];
export const CURRENT_FROM = '2026-08';
export const FIXED_MONTHLY_CHARGES_EGP = 35.6; // ≈ 462.0 - 426.4 (July 2026 bill)

const ok = (body) => ({ status: 200, body: { ok: true, ...body } });
const err = (status, reason) => ({ status, body: { ok: false, reason } });

export const tableFor = (month) => (month >= CURRENT_FROM ? CURRENT_APPROX : PRE_AUG_2026);

export function energyCharge(kwh, r) {
  if (!(kwh > 0)) return 0;
  if (kwh <= 100) return Math.min(kwh, 50) * r[0] + Math.max(0, kwh - 50) * r[1];
  if (kwh <= 650) {
    let cost = 0, lo = 0;
    for (const [hi, rate] of [[200, r[2]], [350, r[3]], [650, r[4]]]) {
      if (kwh <= lo) break;
      cost += (Math.min(kwh, hi) - lo) * rate;
      lo = hi;
    }
    return cost;
  }
  return kwh * (kwh <= 1000 ? r[5] : r[6]);
}

const r2 = (x) => Math.round(x * 100) / 100;

export function monthlyBill(month, kwh, fixedEgp = FIXED_MONTHLY_CHARGES_EGP) {
  const table = tableFor(month);
  const energy = energyCharge(kwh, table);
  const fixed = kwh > 0 ? fixedEgp : 0;
  return {
    month, kwh,
    energyEgp: r2(energy), fixedEgp: fixed, totalEgp: r2(energy + fixed),
    table: table === PRE_AUG_2026 ? 'PRE_AUG_2026' : 'CURRENT_APPROX',
    labels: table === PRE_AUG_2026 ? ['VERIFIED WITH YOUR JULY 2026 BILL', `fixed charges ${APPROX_LABEL}`] : [APPROX_LABEL],
  };
}

/** POST /api/app/bill  { month: "YYYY-MM", kwh, fixedEgp? } — pure computation, writes nothing. */
export function billHandler(body) {
  const month = body?.month;
  if (typeof month !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(month)) return err(400, 'BAD_MONTH');
  const kwh = body?.kwh;
  if (typeof kwh !== 'number' || !Number.isFinite(kwh) || kwh < 0 || kwh > 20000) return err(400, 'BAD_KWH');
  const fee = body?.fixedEgp ?? FIXED_MONTHLY_CHARGES_EGP;
  if (typeof fee !== 'number' || !Number.isFinite(fee) || fee < 0 || fee > 1000) return err(400, 'BAD_FIXED');
  return ok({ bill: monthlyBill(month, kwh, fee) });
}
