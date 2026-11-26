// Digital Twin engine — a faithful Dart port of `cloud/lib/twin.js`.
//
// Same model, same operation order, same rounding, so the app's What-If Lab
// and the backend agree to the last digit. Both suites assert the shared
// golden vectors in `cloud/test/twin_vectors.json`. The backend stays
// authoritative for missions; this engine powers instant, offline what-ifs.
//
// Model: fixed slots (default 5 min) from `startMs` to the deadline (or a 48 h
// horizon). The vehicle draws a constant power while charging; the wallbox has
// no control pilot, so a strategy only chooses WHICH slots to charge in.
// Every result is a SIMULATION.

import 'dart:math' as math;

const twinDefaultStepMin = 5;
const twinHorizonMs = 48 * 3600 * 1000;
const _min = 60000;

enum TwinStrategy {
  now('NOW'),
  window('WINDOW'),
  cheapest('CHEAPEST');

  const TwinStrategy(this.wire);
  final String wire;
}

/// Local time-of-day window [startMin, endMin) — may cross midnight.
class TwinWindow {
  const TwinWindow(this.startMin, this.endMin);
  final int startMin;
  final int endMin;
  Map<String, Object> toJson() => {'startMin': startMin, 'endMin': endMin};
}

class TouPeriod {
  const TouPeriod(this.startMin, this.endMin, this.pricePerKwh);
  final int startMin;
  final int endMin;
  final double pricePerKwh;
}

/// FLAT (one price) or TOU (time-of-use periods). A tiered monthly tariff is
/// NOT time-of-use: the app passes only its current marginal rate as FLAT.
class TwinTariff {
  const TwinTariff.flat(double this.pricePerKwh, {required this.currency, this.note})
      : periods = const [],
        isTou = false;
  const TwinTariff.tou(this.periods, {required this.currency, this.note})
      : pricePerKwh = null,
        isTou = true;

  final bool isTou;
  final double? pricePerKwh;
  final List<TouPeriod> periods;
  final String currency;
  final String? note;
}

class HouseLimit {
  const HouseLimit({required this.limitA, required this.loadA});
  final double limitA;
  final double loadA;
}

class TwinInput {
  const TwinInput({
    required this.startMs,
    required this.tzOffsetMin,
    required this.powerW,
    required this.powerBasis,
    required this.targetWh,
    this.deadlineMs,
    required this.strategy,
    this.window,
    this.tariff,
    this.voltageV,
    this.chargerLimitA,
    this.house,
    this.uncertaintyPct = 0,
    this.stepMin = twinDefaultStepMin,
  });

  final int startMs;
  final int tzOffsetMin;
  final double powerW;
  final String powerBasis;
  final double targetWh;
  final int? deadlineMs;
  final TwinStrategy strategy;
  final TwinWindow? window;
  final TwinTariff? tariff;
  final double? voltageV;
  final double? chargerLimitA;
  final HouseLimit? house;
  final double uncertaintyPct;
  final int stepMin;

  TwinInput withStrategy(TwinStrategy s) => copyWith(strategy: s);

  TwinInput copyWith({double? powerW, double? targetWh, TwinStrategy? strategy, TwinWindow? window, int? deadlineMs}) => TwinInput(
        startMs: startMs,
        tzOffsetMin: tzOffsetMin,
        powerW: powerW ?? this.powerW,
        powerBasis: powerBasis,
        targetWh: targetWh ?? this.targetWh,
        deadlineMs: deadlineMs ?? this.deadlineMs,
        strategy: strategy ?? this.strategy,
        window: window ?? this.window,
        tariff: tariff,
        voltageV: voltageV,
        chargerLimitA: chargerLimitA,
        house: house,
        uncertaintyPct: uncertaintyPct,
        stepMin: stepMin,
      );
}

class TwinSegment {
  TwinSegment(this.startMs, this.endMs, this.energyWh, this.pricePerKwh);
  final double startMs;
  double endMs;
  double energyWh;
  final double? pricePerKwh;
}

class TwinResult {
  TwinResult({
    required this.strategy,
    required this.feasible,
    this.reason,
    this.deliveredWh,
    this.shortfallWh,
    this.startMs,
    this.completionMs,
    this.earliestMs,
    this.latestMs,
    this.worstCaseFeasible = false,
    this.chargingMinutes,
    this.estimatedCost,
    this.currency,
    this.segments = const [],
    this.assumptions = const [],
    this.warnings = const [],
    this.violations = const [],
  });

  final TwinStrategy strategy;
  final bool feasible;

  /// NO_POWER_ESTIMATE | NO_TARGET | DEADLINE_IN_PAST | NO_TIME_OF_USE_TARIFF |
  /// NO_DEADLINE | NO_WINDOW | CONSTRAINT_VIOLATION | TARGET_NOT_REACHED_BEFORE_DEADLINE
  final String? reason;
  final double? deliveredWh;
  final double? shortfallWh;
  final double? startMs;
  final double? completionMs;
  final double? earliestMs;
  final double? latestMs;
  final bool worstCaseFeasible;
  final double? chargingMinutes;
  final double? estimatedCost;
  final String? currency;
  final List<TwinSegment> segments;
  final List<String> assumptions;
  final List<String> warnings;
  final List<String> violations;

  /// Did the strategy apply at all (vs. "not applicable" for missing data)?
  bool get applicable => !const {'NO_TIME_OF_USE_TARIFF', 'NO_DEADLINE', 'NO_WINDOW'}.contains(reason);
}

class TwinComparison {
  TwinComparison(this.results, this.recommended, this.notes);
  final List<TwinResult> results;
  final TwinStrategy? recommended;
  final List<String> notes;
  TwinResult? of(TwinStrategy s) {
    for (final r in results) {
      if (r.strategy == s) return r;
    }
    return null;
  }
}

double? _round(double? v, [int d = 0]) {
  if (v == null) return null;
  final f = math.pow(10, d).toDouble();
  return (v * f).round() / f;
}

/// JS template-literal formatting of a raw number (16 → "16", 16.5 → "16.5").
String _raw(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

String _fmt(double v, [int d = 0]) {
  final r = _round(v, d)!;
  return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();
}

int localMinuteOfDay(num ms, int tzOffsetMin) {
  final m = ((ms + tzOffsetMin * _min) / _min).floor() % 1440;
  return (m + 1440) % 1440;
}

bool inWindow(int minute, TwinWindow? w) {
  if (w == null || w.startMin == w.endMin) return true;
  return w.startMin < w.endMin ? minute >= w.startMin && minute < w.endMin : minute >= w.startMin || minute < w.endMin;
}

double? priceAt(TwinTariff? t, int minute) {
  if (t == null) return null;
  if (!t.isTou) return t.pricePerKwh;
  for (final p in t.periods) {
    if (inWindow(minute, TwinWindow(p.startMin, p.endMin))) return p.pricePerKwh;
  }
  return null;
}

class _Slot {
  _Slot(this.t, this.durMs, this.minute, this.price);
  final int t;
  final int durMs;
  final int minute;
  final double? price;
}

class _Used {
  _Used(this.slot, this.energyWh, this.usedMs);
  final _Slot slot;
  final double energyWh;
  final double usedMs;
}

TwinResult simulatePlan(TwinInput i) {
  final stepMs = i.stepMin * _min;
  final assumptions = <String>[];
  final warnings = <String>[];
  final violations = <String>[];
  final end = i.deadlineMs ?? i.startMs + twinHorizonMs;
  TwinResult fail(String reason) => TwinResult(
      strategy: i.strategy, feasible: false, reason: reason, assumptions: assumptions, warnings: warnings, violations: violations);

  if (!(i.powerW > 0)) return fail('NO_POWER_ESTIMATE');
  if (!(i.targetWh > 0)) return fail('NO_TARGET');
  if (end <= i.startMs) return fail('DEADLINE_IN_PAST');

  assumptions.add('Vehicle draws a constant ${_fmt(i.powerW)} W while charging (${i.powerBasis}).');
  if (i.powerBasis == 'MEASURED_SIMULATED') warnings.add('Power comes from a SIMULATED meter, not a real measurement.');
  if (i.powerBasis == 'MEASURED_UNVERIFIED') warnings.add('Current channel is not calibrated against a reference (UNVERIFIED).');
  assumptions.add('Energy is measured at the wallbox (AC side); battery-side energy is lower by the charging losses.');

  final voltage = i.voltageV;
  final vehicleA = voltage != null && voltage != 0 ? i.powerW / voltage : null;
  if (i.chargerLimitA != null && i.chargerLimitA! > 0 && vehicleA != null && vehicleA > i.chargerLimitA!) {
    violations.add('Vehicle current ${_fmt(vehicleA, 1)} A exceeds the wallbox limit ${_raw(i.chargerLimitA!)} A — the ESP32 would trip (OVERCURRENT).');
  }
  var houseBlocked = false;
  final house = i.house;
  if (house != null) {
    if (vehicleA == null) {
      warnings.add('House headroom not evaluated: no voltage measurement to convert power to current.');
    } else {
      final headroom = house.limitA - house.loadA;
      assumptions.add('House load stays at the measured ${_fmt(house.loadA, 1)} A (limit ${_raw(house.limitA)} A).');
      if (vehicleA > headroom) {
        houseBlocked = true;
        violations.add('Vehicle current ${_fmt(vehicleA, 1)} A exceeds house headroom ${_fmt(headroom, 1)} A — the load manager would keep charging paused.');
      }
    }
  } else {
    assumptions.add('House load not modelled (no real house CT data).');
  }

  if (i.strategy == TwinStrategy.cheapest && (i.tariff?.isTou != true || i.deadlineMs == null)) {
    return fail(i.tariff?.isTou != true ? 'NO_TIME_OF_USE_TARIFF' : 'NO_DEADLINE');
  }
  if (i.strategy == TwinStrategy.window && i.window == null) return fail('NO_WINDOW');

  final slots = <_Slot>[];
  for (var t = i.startMs; t < end; t += stepMs) {
    final minute = localMinuteOfDay(t, i.tzOffsetMin);
    slots.add(_Slot(t, math.min(stepMs, end - t), minute, priceAt(i.tariff, minute)));
  }
  final eligible = i.strategy == TwinStrategy.window ? slots.where((s) => inWindow(s.minute, i.window)).toList() : slots;
  final ordered = i.strategy == TwinStrategy.cheapest
      ? ([...eligible]..sort((a, b) {
          final c = (a.price ?? double.infinity).compareTo(b.price ?? double.infinity);
          return c != 0 ? c : a.t.compareTo(b.t);
        }))
      : eligible;

  ({List<_Used> used, double deliveredWh, double? completionMs}) run(double powerW) {
    var remaining = i.targetWh;
    final used = <_Used>[];
    if (!houseBlocked) {
      for (final s in ordered) {
        if (remaining <= 0) break;
        final cap = (powerW * s.durMs) / 3600000;
        final e = math.min(cap, remaining);
        used.add(_Used(s, e, (e / powerW) * 3600000));
        remaining -= e;
      }
    }
    used.sort((a, b) => a.slot.t.compareTo(b.slot.t));
    final delivered = i.targetWh - math.max(0.0, remaining);
    double? completion;
    if (remaining <= 1e-9 && used.isNotEmpty) {
      completion = used.map((u) => u.slot.t + u.usedMs).reduce(math.max);
    }
    return (used: used, deliveredWh: delivered, completionMs: completion);
  }

  final base = run(i.powerW);
  final u = math.max(0.0, i.uncertaintyPct) / 100;
  final low = u > 0 ? run(i.powerW * (1 - u)) : base;
  final high = u > 0 ? run(i.powerW * (1 + u)) : base;

  final segments = <TwinSegment>[];
  for (final s in base.used) {
    final last = segments.isEmpty ? null : segments.last;
    if (last != null && last.endMs == s.slot.t && last.pricePerKwh == s.slot.price) {
      last.endMs = s.slot.t + s.usedMs;
      last.energyWh += s.energyWh;
    } else {
      segments.add(TwinSegment(s.slot.t.toDouble(), s.slot.t + s.usedMs, s.energyWh, s.slot.price));
    }
  }
  double? cost;
  if (i.tariff != null && base.used.every((s) => s.slot.price != null)) {
    cost = base.used.fold<double>(0, (sum, s) => sum + (s.energyWh / 1000) * s.slot.price!);
  } else if (i.tariff != null) {
    warnings.add('Tariff does not cover every charging slot — cost not estimated.');
  }
  if (i.tariff == null) assumptions.add('No tariff configured — cost not estimated.');
  final feasible = base.completionMs != null && violations.isEmpty;
  final chargingMs = base.used.fold<double>(0, (s, x) => s + x.usedMs);

  return TwinResult(
    strategy: i.strategy,
    feasible: feasible,
    reason: feasible ? null : (violations.isNotEmpty ? 'CONSTRAINT_VIOLATION' : 'TARGET_NOT_REACHED_BEFORE_DEADLINE'),
    deliveredWh: _round(base.deliveredWh, 1),
    shortfallWh: _round(i.targetWh - base.deliveredWh, 1),
    startMs: base.used.isEmpty ? null : base.used.first.slot.t.toDouble(),
    completionMs: base.completionMs,
    earliestMs: high.completionMs,
    latestMs: low.completionMs,
    worstCaseFeasible: low.completionMs != null && violations.isEmpty,
    chargingMinutes: _round(chargingMs / _min, 1),
    estimatedCost: _round(cost, 2),
    currency: i.tariff?.currency,
    segments: [for (final s in segments) TwinSegment(s.startMs, s.endMs, _round(s.energyWh, 1)!, s.pricePerKwh)],
    assumptions: assumptions,
    warnings: warnings,
    violations: violations,
  );
}

TwinComparison compareStrategies(TwinInput input, [List<TwinStrategy> strategies = TwinStrategy.values]) {
  final results = [for (final s in strategies) simulatePlan(input.withStrategy(s))];
  final feasible = results.where((r) => r.feasible).toList();
  final notes = <String>[];
  TwinStrategy? recommended;
  if (feasible.isNotEmpty) {
    final priced = feasible.where((r) => r.estimatedCost != null).toList();
    if (priced.length == feasible.length && input.tariff?.isTou == true) {
      recommended = priced.reduce((a, b) => b.estimatedCost! < a.estimatedCost! ? b : a).strategy;
      notes.add('Recommendation objective: lowest estimated energy cost among plans that meet the target before the deadline.');
    } else {
      recommended = feasible.reduce((a, b) => b.completionMs! < a.completionMs! ? b : a).strategy;
      notes.add('Recommendation objective: earliest completion (no time-of-use prices, so cost is not optimised).');
    }
  }
  return TwinComparison(results, recommended, notes);
}

/// Simulated state at time [t] along a plan (for the timeline scrubber).
class TwinState {
  const TwinState({required this.t, required this.deliveredWh, required this.charging, required this.cost});
  final double t;
  final double deliveredWh;
  final bool charging;
  final double? cost;
}

TwinState stateAt(TwinResult r, double t) {
  var wh = 0.0;
  double? cost = r.currency == null ? null : 0.0;
  var charging = false;
  for (final s in r.segments) {
    if (t < s.startMs) break;
    final frac = s.endMs <= s.startMs ? 1.0 : ((math.min(t, s.endMs) - s.startMs) / (s.endMs - s.startMs)).clamp(0.0, 1.0);
    final e = s.energyWh * frac;
    wh += e;
    if (cost != null) cost = s.pricePerKwh == null ? null : cost + e / 1000 * s.pricePerKwh!;
    if (t < s.endMs) charging = true;
  }
  return TwinState(t: t, deliveredWh: wh, charging: charging, cost: cost);
}
