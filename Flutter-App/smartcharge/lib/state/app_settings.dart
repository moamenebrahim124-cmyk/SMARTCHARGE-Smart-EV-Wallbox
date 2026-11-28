import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../egypt/household_profile.dart';
import '../egypt/approx_household.dart';
import '../l10n/l10n.dart';
import '../models/tariff.dart';
import '../models/tariff_versions.dart';

enum ConnectionMode { simulator, esp32, remote }

enum Esp32TransportKind { webSocket, httpPolling }

enum AlertKind { chargingStarted, chargingStopped, gridFailure, gridRestored, faults, tariff }

/// App-side preferences (persisted on the phone). Wallbox-side configuration
/// such as the current limit is sent to the ESP32 via SET_CONFIG.
class AppSettings extends ChangeNotifier {
  AppSettings(this._prefs);

  final SharedPreferences _prefs;

  static Future<AppSettings> load() async => AppSettings(await SharedPreferences.getInstance()).._applyBuildPreset();

  /// Optional build-time default wallbox, e.g. for bench/integration builds:
  ///   flutter build apk --dart-define=WALLBOX_HOST=192.168.4.1 [--dart-define=WALLBOX_TRANSPORT=http]
  /// Applied once per preset value, so the user can still change it later.
  static const _presetHost = String.fromEnvironment('WALLBOX_HOST');
  static const _presetTransport = String.fromEnvironment('WALLBOX_TRANSPORT');

  /// Cloud relay base URL for remote access, e.g. --dart-define=CLOUD_URL=https://smartcharge-cloud.vercel.app
  static const presetCloudUrl = String.fromEnvironment('CLOUD_URL');

  void _applyBuildPreset() {
    // Demo builds (--dart-define=CLOUD_URL=http://<laptop>:8787): use that backend once per preset value.
    // A pairing token belongs to one backend, so a token from a different backend is dropped (re-pair once).
    if (presetCloudUrl.isNotEmpty && _prefs.getString('cloudPresetApplied') != presetCloudUrl) {
      if ((_prefs.getString('cloudUrl') ?? presetCloudUrl) != presetCloudUrl) {
        _prefs
          ..remove('cloudToken')
          ..remove('cloudDevice');
      }
      _prefs
        ..setString('cloudUrl', presetCloudUrl)
        ..setString('cloudPresetApplied', presetCloudUrl);
    }
    if (_presetHost.isEmpty || _prefs.getString('presetApplied') == _presetHost) return;
    _prefs
      ..setInt('connMode', ConnectionMode.esp32.index)
      ..setString('host', _presetHost)
      ..setInt('port', 80)
      ..setInt('transport', (_presetTransport == 'http' ? Esp32TransportKind.httpPolling : Esp32TransportKind.webSocket).index)
      ..setString('presetApplied', _presetHost);
  }

  ThemeMode get themeMode => ThemeMode.values[_prefs.getInt('themeMode') ?? ThemeMode.dark.index];
  set themeMode(ThemeMode v) => _set(() => _prefs.setInt('themeMode', v.index));

  ConnectionMode get connectionMode => ConnectionMode.values[_prefs.getInt('connMode') ?? 0];
  set connectionMode(ConnectionMode v) => _set(() => _prefs.setInt('connMode', v.index));

  Esp32TransportKind get transport => Esp32TransportKind.values[_prefs.getInt('transport') ?? 0];
  set transport(Esp32TransportKind v) => _set(() => _prefs.setInt('transport', v.index));

  /// Default is the ESP32 soft-AP address.
  String get esp32Host => _prefs.getString('host') ?? '192.168.4.1';
  set esp32Host(String v) => _set(() => _prefs.setString('host', v.trim()));

  int get esp32Port => _prefs.getInt('port') ?? 80;
  set esp32Port(int v) => _set(() => _prefs.setInt('port', v));


  /// Energy target sent to the wallbox (SET_CONFIG autoStopWh). 0 = off.
  int get autoStopKwh => _prefs.getInt('autoStopKwh') ?? 0;
  set autoStopKwh(int v) => _set(() => _prefs.setInt('autoStopKwh', v));

  // ── Remote access (cloud relay) ──
  String get cloudUrl => _prefs.getString('cloudUrl') ?? presetCloudUrl;
  set cloudUrl(String v) => _set(() => _prefs.setString('cloudUrl', v.trim()));

  /// App token from pairing (bound to one wallbox). Null = not paired.
  String? get cloudToken => _prefs.getString('cloudToken');
  String? get cloudDeviceName => _prefs.getString('cloudDevice');
  void setCloudPairing(String token, String deviceLabel) => _set(() async {
        await _prefs.setString('cloudToken', token);
        return _prefs.setString('cloudDevice', deviceLabel);
      });
  void clearCloudPairing() => _set(() async {
        await _prefs.remove('cloudToken');
        return _prefs.remove('cloudDevice');
      });

  bool get haptics => _prefs.getBool('haptics') ?? true;
  set haptics(bool v) => _set(() => _prefs.setBool('haptics', v));

  /// "Reduce effects" (Demo Mode): the Twin scene becomes a static image with
  /// values; the OS reduce-motion setting has the same effect.
  bool get reduceEffects => _prefs.getBool('reduceEffects') ?? false;
  set reduceEffects(bool v) => _set(() => _prefs.setBool('reduceEffects', v));

  // ── Electricity cost ──

  // ── Language (Run 4): Arabic default, English selectable ──
  AppLanguage get language => AppLanguage.fromCode(_prefs.getString('language'));
  set language(AppLanguage v) => _set(() => _prefs.setString('language', v.code));

  // ── Egyptian household (Run 4) ──
  /// Run 7: until the user saves a profile, the owner's real data (one July 2026
  /// bill) is used — never invented values (defaults are labeled "≈").
  HouseholdProfile get householdProfile =>
      HouseholdProfile.fromJsonString(_prefs.getString('householdProfile')) ?? ownerHouseholdProfile;
  set householdProfile(HouseholdProfile p) => _set(() => _prefs.setString('householdProfile', p.toJsonString()));

  /// Fixed tariff table chosen by the user; null = by billing month (TariffBook.forMonth).
  TariffVersion? get tariffVersionOverride => TariffBook.byId(_prefs.getString('tariffVersion'));
  set tariffVersionOverride(TariffVersion? v) =>
      _set(() => v == null ? _prefs.remove('tariffVersion') : _prefs.setString('tariffVersion', v.id));

  /// Fixed monthly charges: the profile's fee, else ≈ 35.6 EGP implied by the
  /// user's July 2026 bill (Run 7). Never derived from the bills being checked
  /// (that would make every bill "match").
  double get fixedChargesEgp => householdProfile.serviceFeeEgp ?? TariffBook.approxFixedChargesEgp;

  /// True when [fixedChargesEgp] is not a value the user typed (≈ label).
  bool get fixedChargesIsApprox => householdProfile.serviceFeeEgp == null;

  /// Bill calculator from the profile (meter type, service fee, coded rate) and the tariff rule.
  BillCalculator get billCalculator {
    final p = householdProfile;
    return BillCalculator(
      rule: tariff.rule,
      serviceFeeEgp: fixedChargesEgp,
      meterType: p.meterType ?? MeterType.prepaid,
      codedRateOverride: p.codedRateEgp,
      versionOverride: tariffVersionOverride,
    );
  }

  /// Tariff used for all cost figures. Default: the versioned table valid this
  /// month (TariffBook) with the service fee from the household profile; a
  /// custom tariff saved in Settings → Electricity tariff takes precedence.
  ElectricityTariff get tariff {
    final custom = ElectricityTariff.fromJsonString(_prefs.getString('tariff'));
    if (custom != null) return custom;
    return defaultTariff;
  }

  /// The versioned table valid this month (or the user's fixed choice) with the
  /// fixed monthly charges ([fixedChargesEgp], ≈ 35.6 EGP unless entered).
  ElectricityTariff get defaultTariff {
    final now = DateTime.now();
    final v = tariffVersionOverride ?? TariffBook.forMonthOrEarliest(now.year, now.month);
    return v.tariff.copyWith(monthlyFixedFeeEgp: fixedChargesEgp);
  }
  set tariff(ElectricityTariff t) => _set(() => _prefs.setString('tariff', t.toJsonString()));
  void resetTariff() => _set(() => _prefs.remove('tariff'));
  bool get tariffIsDefault => _prefs.getString('tariff') == null;

  /// Household consumption besides the EV, kWh per month (it decides the bracket).
  /// Run 7: without a user value, ≈ the calibrated model's kWh for this month.
  double get householdKwhPerMonth => householdKwhFor(DateTime.now());

  /// Household kWh for the billing month starting at [periodStart]: the user's
  /// value, else ≈ [ApproxHousehold.monthlyKwh] (model calibrated to the July bill).
  double householdKwhFor(DateTime periodStart) =>
      _prefs.getDouble('householdKwh') ?? ApproxHousehold.monthlyKwh(periodStart.year, periodStart.month);

  /// True when the household kWh is the model's approximate value.
  bool get householdKwhIsApprox => _prefs.getDouble('householdKwh') == null;
  set householdKwhPerMonth(double v) => _set(() => _prefs.setDouble('householdKwh', v.clamp(0, 100000).toDouble()));

  /// Day of the month the meter is read / billing cycle starts (1–28).
  int get billingStartDay => _prefs.getInt('billingDay') ?? 1;
  set billingStartDay(int v) => _set(() => _prefs.setInt('billingDay', v.clamp(1, 28)));

  /// Warn this many kWh before the next (more expensive) bracket.
  double get bracketWarnKwh => _prefs.getDouble('bracketWarnKwh') ?? 20;
  set bracketWarnKwh(double v) => _set(() => _prefs.setDouble('bracketWarnKwh', v.clamp(1, 500).toDouble()));

  // ── Vehicle profile (user-entered; this wallbox cannot read the vehicle) ──

  /// Usable battery capacity [kWh]. Null = not entered.
  double? get vehicleCapacityKwh => _prefs.getDouble('vehCapKwh');
  set vehicleCapacityKwh(double? v) => _set(() => v == null ? _prefs.remove('vehCapKwh') : _prefs.setDouble('vehCapKwh', v.clamp(1, 250).toDouble()));

  /// Driving efficiency [km/kWh] for range estimates. Null = not entered.
  double? get vehicleKmPerKwh => _prefs.getDouble('vehKmPerKwh');
  set vehicleKmPerKwh(double? v) => _set(() => v == null ? _prefs.remove('vehKmPerKwh') : _prefs.setDouble('vehKmPerKwh', v.clamp(1, 15).toDouble()));

  /// Wall-to-battery charging efficiency [%]. Null = not entered (estimates
  /// then state the 90 % default as an assumption).
  double? get chargingEfficiencyPct => _prefs.getDouble('vehChgEff');
  set chargingEfficiencyPct(double? v) => _set(() => v == null ? _prefs.remove('vehChgEff') : _prefs.setDouble('vehChgEff', v.clamp(50, 100).toDouble()));

  /// Battery % the user read from the car at the start of a session.
  double? sessionStartSoc(String sessionId) => _prefs.getDouble('soc.$sessionId');
  void setSessionStartSoc(String sessionId, double? pct) => _set(() =>
      pct == null ? _prefs.remove('soc.$sessionId') : _prefs.setDouble('soc.$sessionId', pct.clamp(0, 100).toDouble()));

  bool alertEnabled(AlertKind k) => _prefs.getBool('alert.${k.name}') ?? true;
  void setAlert(AlertKind k, bool v) => _set(() => _prefs.setBool('alert.${k.name}', v));

  void _set(Future<bool> Function() write) {
    write();
    notifyListeners();
  }
}
