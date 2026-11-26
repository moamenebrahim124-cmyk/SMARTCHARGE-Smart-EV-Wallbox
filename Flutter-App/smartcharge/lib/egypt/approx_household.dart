import '../models/tariff_versions.dart';
import 'approx_monthly_kwh.dart';
import 'household_profile.dart';

/// Run 7: approximate ("≈ Approx." / "تقريباً") household values used where the
/// user has entered nothing. Real bills stay in [HouseholdProfile.bills]; the
/// modeled monthly kWh ([approxMonthlyKwh]) are kept separate and never shown
/// as bills.
abstract final class ApproxHousehold {
  /// Defaults shown with the "≈" label in the household profile.
  static const residents = 4;
  static const airConditioners = '2 × 1.5 HP';
  static const waterHeaterKw = 1.5;
  static const evBatteryKwh = 40.0;
  static const chargerSettingA = 16.0;

  /// Household kWh for a billing month from the calibrated model. Months outside
  /// the modeled year (Nov 2025 .. Oct 2026) use the same calendar month of the
  /// nearest modeled year.
  static double monthlyKwh(int year, int month) {
    final key = '$year-${month.toString().padLeft(2, '0')}';
    final exact = approxMonthlyKwh[key];
    if (exact != null) return exact;
    final mm = month.toString().padLeft(2, '0');
    for (final e in approxMonthlyKwh.entries) {
      if (e.key.endsWith('-$mm')) return e.value;
    }
    return approxCalibrationBillKwh;
  }
}

/// The owner's real data (Run 7): ONE postpaid bill, July 2026, 352 kWh,
/// 462.0 EGP — the same as edge_ai/config/egypt_household_profile.json. Used
/// as the app's household profile until the user saves their own.
const ownerHouseholdProfile = HouseholdProfile(
  meterType: MeterType.postpaid,
  bills: [BillEntry(month: approxCalibrationBillMonth, kwh: approxCalibrationBillKwh, amountEgp: 462.0)],
);
