import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../egypt/household_profile.dart';
import '../models/models.dart';
import '../models/tariff.dart';
import 'app_settings.dart';
import 'energy_ledger.dart';
import 'wallbox_controller.dart';

/// Everything the cost dashboard shows, computed from one point in time.
@immutable
class CostSnapshot {
  const CostSnapshot({
    required this.tariff,
    required this.periodStart,
    required this.periodEnd,
    required this.elapsedFraction,
    required this.evKwh,
    required this.householdKwh,
    required this.householdMonthlyKwh,
    required this.bracketIndex,
    required this.ratePerKwh,
    required this.billSoFarEgp,
    required this.evCostEgp,
    required this.projectedKwh,
    required this.projectedBracketIndex,
    required this.projectedBillEgp,
    required this.nextThresholdKwh,
    required this.remainingKwh,
    required this.nextRatePerKwh,
    required this.crossingCostEgp,
    required this.projectedImpactEgp,
    required this.livePowerW,
    required this.liveCostPerHourEgp,
    required this.sessionKwh,
    required this.sessionCostEgp,
    this.householdSource = HouseholdSource.estimate,
    this.householdIsApprox = false,
  });

  /// Run 7: the household kWh is the calibrated model's ≈ value (no user input).
  final bool householdIsApprox;

  final ElectricityTariff tariff;
  final DateTime periodStart;
  final DateTime periodEnd;

  /// 0…1 of the billing period elapsed.
  final double elapsedFraction;

  /// Month-to-date EV energy recorded by the app [kWh].
  final double evKwh;

  /// Month-to-date household share (monthly estimate × elapsed fraction) [kWh].
  final double householdKwh;
  final double householdMonthlyKwh;
  double get totalKwh => evKwh + householdKwh;

  final int bracketIndex;

  /// Price of the next kWh now [EGP/kWh].
  final double ratePerKwh;

  /// Bill for the consumption so far (incl. fixed fee) [EGP].
  final double billSoFarEgp;

  /// Part of [billSoFarEgp] caused by EV charging [EGP].
  final double evCostEgp;

  final double projectedKwh;
  final int projectedBracketIndex;

  /// Estimated bill for the whole billing period [EGP].
  final double projectedBillEgp;

  /// Upper limit of the current bracket (null in the top bracket).
  final double? nextThresholdKwh;
  final double? remainingKwh;
  final double? nextRatePerKwh;

  /// Extra EGP for the first kWh above the threshold (re-pricing jump included).
  final double? crossingCostEgp;

  /// Extra EGP this month because the projection exceeds the threshold.
  final double projectedImpactEgp;

  final double? livePowerW;
  final double? liveCostPerHourEgp;
  final double? sessionKwh;
  final double? sessionCostEgp;

  /// Where [householdKwh] comes from (Run 4: the box has no house sensor).
  final HouseholdSource householdSource;
}

/// Source of the month-to-date household kWh.
enum HouseholdSource {
  /// User's meter readings (REAL mode), minus the EV kWh the box measured.
  meter,

  /// User's monthly estimate × elapsed fraction (ESTIMATE).
  estimate,
}

/// Tracks month-to-date consumption and cost; raises bracket alerts.
class CostTracker extends ChangeNotifier {
  CostTracker({
    required this.settings,
    required this.wallbox,
    required this.prefs,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppSettings settings;
  final WallboxController wallbox;
  final SharedPreferences prefs;
  final DateTime Function() _clock;

  late EnergyLedger _ledger;
  String _scope = '';
  Timer? _ticker;
  final _alertCtrl = StreamController<AppAlert>.broadcast();
  CostSnapshot? _snapshot;

  Stream<AppAlert> get alerts => _alertCtrl.stream;
  CostSnapshot get snapshot => _snapshot ??= _compute();
  EnergyLedger get ledger => _ledger;

  void start() {
    _loadLedger();
    wallbox.activeSession.addListener(_onSession);
    wallbox.measurements.addListener(_onMeasurements);
    wallbox.addListener(_onController);
    settings.addListener(_onSettings);
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
    _refresh();
  }

  void _loadLedger() {
    _scope = settings.connectionMode.name;
    _ledger = EnergyLedger(prefs, _scope)..load();
  }

  ({DateTime start, DateTime end}) get _period => billingPeriod(_clock(), settings.billingStartDay);

  void _onSettings() {
    if (settings.connectionMode.name != _scope) {
      _ledger.save(force: true);
      _loadLedger();
    }
    _refresh();
  }

  void _onSession() {
    final s = wallbox.activeSession.value;
    if (s != null && s.energyMeasured) {  // unmeasured energy is never billed as 0 kWh
      _ledger.ensurePeriod(_period.start);
      _ledger.recordSession(s.sessionId, s.energyWh, now: _clock());
    }
    _refresh();
  }

  void _onMeasurements() {
    // Live cost per hour follows power at 2 Hz; recompute cheaply.
    _snapshot = null;
    notifyListeners();
  }

  /// Session history changed (≤ 12 entries): count sessions that finished
  /// while the app was closed; already-counted ones add nothing.
  void _onController() {
    final list = wallbox.sessions;
    if (list.isEmpty) return;
    final p = _period.start;
    _ledger.ensurePeriod(p);
    final added = _ledger.reconcile([
      for (final s in list)
        if (!s.isActive && s.energyMeasured) (id: s.sessionId, energyWh: s.energyWh, end: s.endTime),
    ], p);
    if (added > 0) _refresh();
  }

  void _refresh() {
    _ledger.ensurePeriod(_period.start);
    _snapshot = _compute();
    _evaluateAlerts(_snapshot!);
    notifyListeners();
  }

  CostSnapshot _compute() {
    final t = settings.tariff;
    final now = _clock();
    final per = _period;
    // Calendar (wall-clock) time, so DST changes do not skew the fraction.
    DateTime wall(DateTime d) => DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
    final total = wall(per.end).difference(wall(per.start)).inSeconds;
    final elapsed = (wall(now).difference(wall(per.start)).inSeconds / total).clamp(0.0, 1.0);
    final ev = _ledger.evWh / 1000;
    final monthly = settings.householdKwhFor(per.start);
    var approx = settings.householdKwhIsApprox;
    var house = monthly * elapsed;
    var source = HouseholdSource.estimate;
    // REAL mode: the user's meter readings are the household source when they cover this period.
    if (settings.connectionMode != ConnectionMode.simulator) {
      final mtd = MeterMonthToDate.compute(settings.householdProfile.meterReadings, per.start, evKwhInPeriod: ev);
      if (mtd != null) {
        house = mtd.householdKwh;
        source = HouseholdSource.meter;
        approx = false;
      }
    }
    final tot = ev + house;

    // Projection: household at its monthly estimate, EV extrapolated from its
    // pace so far (at least one day elapsed to avoid huge early estimates).
    final minFrac = 86400 / total;
    final projected = monthly + ev / (elapsed < minFrac ? minFrac : elapsed);

    final idx = t.bracketIndexFor(tot);
    final thr = t.nextThreshold(tot);
    final nextIdx = thr == null ? null : t.bracketIndexFor(thr + 0.001);
    double impact = 0;
    if (thr != null && projected > thr) {
      impact = t.energyCharge(projected) - (t.energyCharge(thr) + (projected - thr) * t.rate(idx));
      if (impact < 0) impact = 0;
    }

    final m = wallbox.measurements.value;
    final live = wallbox.isLive && wallbox.chargingStatus == ChargingStatus.charging ? m?.power : null;
    final session = wallbox.activeSession.value;
    final sKwh = session == null || !session.energyMeasured ? null : session.energyWh / 1000;
    final sCost = sKwh == null ? null : t.energyCharge(tot) - t.energyCharge((tot - sKwh).clamp(0, double.infinity));

    return CostSnapshot(
      tariff: t,
      periodStart: per.start,
      periodEnd: per.end,
      elapsedFraction: elapsed,
      evKwh: ev,
      householdKwh: house,
      householdSource: source,
      householdIsApprox: approx,
      householdMonthlyKwh: monthly,
      bracketIndex: idx,
      ratePerKwh: t.marginalRate(tot),
      billSoFarEgp: t.bill(tot),
      evCostEgp: t.energyCharge(tot) - t.energyCharge(house),
      projectedKwh: projected,
      projectedBracketIndex: t.bracketIndexFor(projected),
      projectedBillEgp: t.bill(projected),
      nextThresholdKwh: thr,
      remainingKwh: thr == null ? null : thr - tot,
      nextRatePerKwh: nextIdx == null ? null : t.rate(nextIdx),
      crossingCostEgp: thr == null ? null : t.crossingCost(thr),
      projectedImpactEgp: impact,
      livePowerW: live,
      liveCostPerHourEgp: live == null ? null : live / 1000 * t.marginalRate(tot),
      sessionKwh: sKwh,
      sessionCostEgp: sCost,
    );
  }

  static String egp(double v) => '${v.toStringAsFixed(v.abs() >= 100 ? 0 : 2)} EGP';

  void _evaluateAlerts(CostSnapshot s) {
    final t = s.tariff;
    final idx = s.bracketIndex;
    final last = _ledger.lastBracket;
    if (last < 0) {
      // First evaluation this period: remember where we are, no alert for the past.
      _ledger.setLastBracket(idx);
    } else if (idx > last) {
      _ledger.setLastBracket(idx);
      if (!_ledger.wasNotified('enter:$idx')) {
        _ledger.markNotified('enter:$idx');
        final thr = s.nextThresholdKwh;
        _alert(
          EventSeverity.warning,
          'Higher tariff bracket: ${t.rangeLabel(idx)}',
          'Now ${s.ratePerKwh.toStringAsFixed(2)} EGP/kWh (${s.totalKwh.toStringAsFixed(0)} kWh this month). '
              'Estimated bill ${egp(s.projectedBillEgp)}'
              '${thr == null ? '' : ' · next limit ${thr.toStringAsFixed(0)} kWh'}.',
        );
      }
    }
    final thr = s.nextThresholdKwh;
    final rem = s.remainingKwh;
    if (thr != null && rem != null && rem > 0 && rem <= settings.bracketWarnKwh) {
      final next = t.bracketIndexFor(thr + 0.001);
      final key = 'approach:$next';
      if (!_ledger.wasNotified(key)) {
        _ledger.markNotified(key);
        _alert(
          EventSeverity.warning,
          'Approaching ${t.rangeLabel(next)} bracket',
          '${rem.toStringAsFixed(1)} kWh left before ${s.nextRatePerKwh!.toStringAsFixed(2)} EGP/kWh '
              '(now ${s.ratePerKwh.toStringAsFixed(2)}). Crossing ${thr.toStringAsFixed(0)} kWh adds '
              '${egp(s.crossingCostEgp!)} for the next kWh'
              '${s.projectedImpactEgp > 0 ? '; about +${egp(s.projectedImpactEgp)} this month at your pace' : ''}.',
        );
      }
    }
  }

  void _alert(EventSeverity sev, String title, String msg) {
    if (!settings.alertEnabled(AlertKind.tariff) || _alertCtrl.isClosed) return;
    _alertCtrl.add(AppAlert(AlertKind.tariff, sev, title, msg));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    wallbox.activeSession.removeListener(_onSession);
    wallbox.measurements.removeListener(_onMeasurements);
    wallbox.removeListener(_onController);
    settings.removeListener(_onSettings);
    _ledger.save(force: true);
    _alertCtrl.close();
    super.dispose();
  }
}
