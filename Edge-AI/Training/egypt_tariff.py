"""Run 7 — Egyptian residential tariff (segmented rule) in Python, mirror of
smartcharge/lib/models/tariff_versions.dart.

Rule (both tables): <= 100 kWh: 0-50 @b1, 51-100 @b2 (protected);
101-650 kWh: progressive from 0 kWh: 0-200 @b3, 201-350 @b4, 351-650 @b5;
651-1000 kWh: ALL kWh @b6; > 1000 kWh: ALL kWh @b7.

    PRE_AUG_2026   before 2026-08-01, reproduces the user's July 2026 bill
                   (352 kWh -> 426.4 EGP energy + 35.6 fixed = 462.0 EGP)
    CURRENT_APPROX from 2026-08-01 (current, approximate)
Fixed monthly charges ~35.6 EGP = 462.0 - 426.4 from the July 2026 bill.
"""
from __future__ import annotations

APPROX_LABEL = "≈ Approx."
APPROX_LABEL_AR = "تقريباً"

LIMITS = (50, 100, 200, 350, 650, 1000)
PRE_AUG_2026 = (0.68, 0.78, 0.95, 1.55, 1.95, 2.10, 2.58)
CURRENT_APPROX = (0.68, 0.87, 1.00, 1.73, 2.18, 2.35, 2.89)
CURRENT_FROM = "2026-08"
FIXED_MONTHLY_CHARGES_EGP = 35.6   # ≈ from the July 2026 bill (462.0 - 426.4)


def table_for(month: str) -> tuple:
    """Tariff table valid in the billed month ("YYYY-MM")."""
    return CURRENT_APPROX if month >= CURRENT_FROM else PRE_AUG_2026


def energy_charge(kwh: float, rates: tuple) -> float:
    if kwh <= 0:
        return 0.0
    if kwh <= 100:
        return min(kwh, 50) * rates[0] + max(0.0, kwh - 50) * rates[1]
    if kwh <= 650:
        cost, lo = 0.0, 0.0
        for hi, r in zip((200, 350, 650), rates[2:5]):
            if kwh <= lo:
                break
            cost += (min(kwh, hi) - lo) * r
            lo = hi
        return cost
    return kwh * (rates[5] if kwh <= 1000 else rates[6])


def bill(month: str, kwh: float, fixed_egp: float = FIXED_MONTHLY_CHARGES_EGP) -> dict:
    e = energy_charge(kwh, table_for(month))
    return {"month": month, "kwh": kwh, "energy_egp": round(e, 2), "fixed_egp": fixed_egp if kwh > 0 else 0.0,
            "total_egp": round(e + (fixed_egp if kwh > 0 else 0.0), 2),
            "table": "PRE_AUG_2026" if table_for(month) is PRE_AUG_2026 else "CURRENT_APPROX"}


def fixed_charges_from_bill(month: str, kwh: float, amount_egp: float) -> float:
    """Fixed monthly charges implied by one bill: amount - energy charge."""
    return round(amount_egp - energy_charge(kwh, table_for(month)), 2)
