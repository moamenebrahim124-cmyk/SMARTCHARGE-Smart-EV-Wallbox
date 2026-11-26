import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/tariff_versions.dart';

/// Label for values the user has not entered (never presented as user data).
/// Run 7: the single approximate label "≈ Approx." (Arabic "تقريباً").
const kDefaultNotUserData = '≈ Approx.';

@immutable
class BillEntry {
  const BillEntry({required this.month, required this.kwh, this.amountEgp});

  /// "YYYY-MM".
  final String month;
  final double kwh;
  final double? amountEgp;

  int get year => int.parse(month.substring(0, 4));
  int get monthNumber => int.parse(month.substring(5, 7));

  Map<String, dynamic> toJson() => {'month': month, 'kwh': kwh, 'amount_egp': amountEgp};
}

@immutable
class MeterReading {
  const MeterReading({required this.date, required this.readingKwh});
  final DateTime date;
  final double readingKwh;
  Map<String, dynamic> toJson() => {
        'date': '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
        'reading_kwh': readingKwh,
      };
}

@immutable
class AirConditioner {
  const AirConditioner({required this.hp, required this.inverter});
  final double hp;
  final bool inverter;
  Map<String, dynamic> toJson() => {'hp': hp, 'inverter': inverter};
}

/// The user's household (mirror of edge_ai/config/egypt_household_profile.json).
/// Every field is optional: missing values stay null and are never invented.
@immutable
class HouseholdProfile {
  const HouseholdProfile({
    this.city = 'Cairo',
    this.latitude = 30.04,
    this.longitude = 31.24,
    this.meterType,
    this.bills = const [],
    this.meterReadings = const [],
    this.serviceFeeEgp,
    this.codedRateEgp,
    this.residents,
    this.airConditioners = const [],
    this.waterHeaterPresent,
    this.waterHeaterKw,
    this.evBatteryKwh,
    this.chargerSettingA,
  });

  final String city;
  final double latitude, longitude;
  final MeterType? meterType;
  final List<BillEntry> bills;
  final List<MeterReading> meterReadings;
  final double? serviceFeeEgp;

  /// Coded-meter flat rate from the user's bill (EGP/kWh).
  final double? codedRateEgp;
  final int? residents;
  final List<AirConditioner> airConditioners;
  final bool? waterHeaterPresent;
  final double? waterHeaterKw;
  final double? evBatteryKwh;
  final double? chargerSettingA;

  bool get isEmpty =>
      meterType == null && bills.isEmpty && meterReadings.isEmpty && serviceFeeEgp == null && residents == null &&
      airConditioners.isEmpty && waterHeaterPresent == null && evBatteryKwh == null && chargerSettingA == null;

  /// Field → "USER" or [kDefaultNotUserData] / "MISSING".
  Map<String, String> get provenance => {
        'meter_type': meterType == null ? kDefaultNotUserData : 'USER',
        'monthly_bills': bills.isEmpty ? 'MISSING' : 'USER',
        'customer_service_fee_egp': serviceFeeEgp == null ? kDefaultNotUserData : 'USER',
        'residents': residents == null ? kDefaultNotUserData : 'USER',
        'air_conditioners': airConditioners.isEmpty ? kDefaultNotUserData : 'USER',
        'electric_water_heater': waterHeaterPresent == null ? kDefaultNotUserData : 'USER',
        'ev.usable_battery_kwh': evBatteryKwh == null ? kDefaultNotUserData : 'USER',
        'ev.charger_setting_a': chargerSettingA == null ? kDefaultNotUserData : 'USER',
      };

  /// Validation messages (empty = valid). Keys are stable for translation.
  List<String> validate() {
    final e = <String>[];
    final seen = <String>{};
    final monthRe = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');
    for (final b in bills) {
      if (!monthRe.hasMatch(b.month)) e.add('bill_month_format');
      if (!seen.add(b.month)) e.add('bill_month_duplicate');
      if (!(b.kwh >= 0 && b.kwh <= 20000)) e.add('bill_kwh_range');
      if (b.amountEgp != null && !(b.amountEgp! >= 0 && b.amountEgp! <= 200000)) e.add('bill_amount_range');
    }
    final r = [...meterReadings]..sort((a, b) => a.date.compareTo(b.date));
    for (var i = 1; i < r.length; i++) {
      if (r[i].readingKwh < r[i - 1].readingKwh) e.add('reading_decreasing');
    }
    if (serviceFeeEgp != null && !(serviceFeeEgp! >= 0 && serviceFeeEgp! <= 1000)) e.add('fee_range');
    if (codedRateEgp != null && !(codedRateEgp! > 0 && codedRateEgp! <= 50)) e.add('coded_rate_range');
    if (residents != null && !(residents! >= 1 && residents! <= 30)) e.add('residents_range');
    for (final a in airConditioners) {
      if (!(a.hp >= 0.75 && a.hp <= 6)) e.add('ac_hp_range');
    }
    if (waterHeaterKw != null && !(waterHeaterKw! > 0 && waterHeaterKw! <= 6)) e.add('heater_kw_range');
    if (evBatteryKwh != null && !(evBatteryKwh! >= 5 && evBatteryKwh! <= 200)) e.add('battery_range');
    if (chargerSettingA != null && !(chargerSettingA! >= 6 && chargerSettingA! <= 32)) e.add('charger_range');
    if (!(latitude >= 21 && latitude <= 32 && longitude >= 24 && longitude <= 37)) e.add('location_egypt');
    return e.toSet().toList();
  }

  /// The JSON format of edge_ai/config/egypt_household_profile.json.
  Map<String, dynamic> toJson() => {
        'city': city,
        'latitude': latitude,
        'longitude': longitude,
        'meter_type': meterType?.wire,
        'monthly_bills': [for (final b in bills) b.toJson()],
        'meter_readings': [for (final r in meterReadings) r.toJson()],
        'customer_service_fee_egp': serviceFeeEgp,
        'coded_rate_egp': codedRateEgp,
        'residents': residents,
        'air_conditioners': [for (final a in airConditioners) a.toJson()],
        'electric_water_heater': {'present': waterHeaterPresent, 'kw': waterHeaterKw},
        'other_large_loads': const [],
        'ev': {'usable_battery_kwh': evBatteryKwh, 'charger_setting_a': chargerSettingA},
      };

  String toJsonString({bool pretty = false}) => pretty ? const JsonEncoder.withIndent('  ').convert(toJson()) : jsonEncode(toJson());

  static double? _d(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);

  static HouseholdProfile fromJson(Map<String, dynamic> j) {
    final wh = (j['electric_water_heater'] as Map?) ?? const {};
    final ev = (j['ev'] as Map?) ?? const {};
    return HouseholdProfile(
      city: j['city'] as String? ?? 'Cairo',
      latitude: _d(j['latitude']) ?? 30.04,
      longitude: _d(j['longitude']) ?? 31.24,
      meterType: MeterType.fromWire(j['meter_type'] as String?),
      bills: [
        for (final b in (j['monthly_bills'] as List? ?? const []))
          if (b is Map && b['month'] is String && _d(b['kwh']) != null)
            BillEntry(month: b['month'] as String, kwh: _d(b['kwh'])!, amountEgp: _d(b['amount_egp'])),
      ],
      meterReadings: [
        for (final r in (j['meter_readings'] as List? ?? const []))
          if (r is Map && DateTime.tryParse('${r['date']}') != null && _d(r['reading_kwh']) != null)
            MeterReading(date: DateTime.parse('${r['date']}'), readingKwh: _d(r['reading_kwh'])!),
      ],
      serviceFeeEgp: _d(j['customer_service_fee_egp']),
      codedRateEgp: _d(j['coded_rate_egp']),
      residents: (j['residents'] as num?)?.toInt(),
      airConditioners: [
        for (final a in (j['air_conditioners'] as List? ?? const []))
          if (a is Map && _d(a['hp']) != null) AirConditioner(hp: _d(a['hp'])!, inverter: a['inverter'] == true),
      ],
      waterHeaterPresent: wh['present'] as bool?,
      waterHeaterKw: _d(wh['kw']),
      evBatteryKwh: _d(ev['usable_battery_kwh']),
      chargerSettingA: _d(ev['charger_setting_a']),
    );
  }

  static HouseholdProfile? fromJsonString(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  HouseholdProfile copyWith({
    MeterType? meterType,
    List<BillEntry>? bills,
    List<MeterReading>? meterReadings,
    double? serviceFeeEgp,
    double? codedRateEgp,
    int? residents,
    List<AirConditioner>? airConditioners,
    bool? waterHeaterPresent,
    double? waterHeaterKw,
    double? evBatteryKwh,
    double? chargerSettingA,
  }) =>
      HouseholdProfile(
        city: city,
        latitude: latitude,
        longitude: longitude,
        meterType: meterType ?? this.meterType,
        bills: bills ?? this.bills,
        meterReadings: meterReadings ?? this.meterReadings,
        serviceFeeEgp: serviceFeeEgp ?? this.serviceFeeEgp,
        codedRateEgp: codedRateEgp ?? this.codedRateEgp,
        residents: residents ?? this.residents,
        airConditioners: airConditioners ?? this.airConditioners,
        waterHeaterPresent: waterHeaterPresent ?? this.waterHeaterPresent,
        waterHeaterKw: waterHeaterKw ?? this.waterHeaterKw,
        evBatteryKwh: evBatteryKwh ?? this.evBatteryKwh,
        chargerSettingA: chargerSettingA ?? this.chargerSettingA,
      );
}

/// Month-to-date household consumption from the user's meter readings (REAL
/// mode: the box has no house sensor). The meter measures the whole house
/// including the EV, so the household share = meter delta − EV kWh recorded
/// by the box over the same interval.
@immutable
class MeterMonthToDate {
  const MeterMonthToDate({required this.totalKwh, required this.householdKwh, required this.fromDate, required this.toDate, required this.periodStartInterpolated});
  final double totalKwh;
  final double householdKwh;
  final DateTime fromDate, toDate;

  /// False when no reading exists before the period start (first reading used).
  final bool periodStartInterpolated;

  static MeterMonthToDate? compute(List<MeterReading> readings, DateTime periodStart, {required double evKwhInPeriod}) {
    final r = [...readings]..sort((a, b) => a.date.compareTo(b.date));
    final inPeriod = r.where((x) => !x.date.isBefore(periodStart)).toList();
    if (inPeriod.isEmpty) return null;
    final before = r.where((x) => x.date.isBefore(periodStart)).toList();
    final last = inPeriod.last;
    double startReading;
    DateTime from;
    bool interp;
    if (before.isNotEmpty) {
      final a = before.last, b = inPeriod.first;
      final span = b.date.difference(a.date).inSeconds;
      final f = span <= 0 ? 0.0 : periodStart.difference(a.date).inSeconds / span;
      startReading = a.readingKwh + f * (b.readingKwh - a.readingKwh);
      from = periodStart;
      interp = true;
    } else {
      if (inPeriod.length < 2) return null;
      startReading = inPeriod.first.readingKwh;
      from = inPeriod.first.date;
      interp = false;
    }
    final total = (last.readingKwh - startReading).clamp(0, double.infinity).toDouble();
    return MeterMonthToDate(
      totalKwh: total,
      householdKwh: (total - evKwhInPeriod).clamp(0, double.infinity).toDouble(),
      fromDate: from,
      toDate: last.date,
      periodStartInterpolated: interp,
    );
  }
}
