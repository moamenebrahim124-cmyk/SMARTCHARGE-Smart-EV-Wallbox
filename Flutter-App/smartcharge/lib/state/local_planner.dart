// Offline goal planner (Demo Mode, 2026-11-18).
//
// When the app is not paired, the cloud is unreachable or Gemini is not
// configured, the Planner still works: the goal is parsed on the phone
// (LocalIntentSource, Arabic/English), the same deterministic Digital Twin
// the Lab uses computes the scenarios, and the Offline AI explains them.
// The response has the SAME JSON shape as POST /api/app/planner so the
// existing Planner UI renders it unchanged. Everything is labelled
// "validated locally" — the backend did not recompute it.
//
// Nothing here can execute: it returns data only.

import '../ai/offline_ai.dart';
import '../assistant/goal.dart' show resolveClock;
import '../assistant/local_intent_source.dart';
import '../models/tariff.dart';
import '../twin/scenario.dart';
import '../twin/twin_engine.dart';

class LocalPlannerContext {
  const LocalPlannerContext({
    required this.now,
    required this.tariff,
    this.monthToDateKwh = 0,
    this.defaultCapacityKwh,
    this.efficiencyPct,
    this.lang = 'en',
    required this.time,
  });
  final DateTime now;
  final ElectricityTariff tariff;
  final double monthToDateKwh;
  final double? defaultCapacityKwh;
  final double? efficiencyPct;
  final String lang;
  final String Function(double ms) time;
}

const nominalVoltageV = 230.0;

/// Merges a user message (parsed offline) into [goal].
Map<String, dynamic> mergeMessage(Map<String, dynamic> goal, String message, DateTime now) {
  final r = LocalIntentSource.parse(message);
  final s = r.intent.slots;
  final g = Map<String, dynamic>.from(goal);
  g['language'] = r.intent.language;
  if (s.currentSocPct != null) g['currentSocPct'] = s.currentSocPct;
  if (s.targetSocPct != null) g['targetSocPct'] = s.targetSocPct;
  if (s.batteryCapacityKwh != null) g['batteryCapacityKwh'] = s.batteryCapacityKwh;
  if (s.chargerSettingA != null) g['chargerSettingA'] = s.chargerSettingA;
  if (s.noDeadline) {
    g['noDeadline'] = true;
    g.remove('departureAtMs');
  }
  if (s.deadlineTime != null) {
    final res = resolveClock(s.deadlineTime!, s.deadlineDay, DateTime(now.year, now.month, now.day, now.hour, now.minute),
        ambiguous: s.deadlineAmPmAmbiguous);
    final t = res.time ?? (res.options.isNotEmpty ? res.options.first : null);
    if (t != null) {
      g['departureAtMs'] = t.millisecondsSinceEpoch;
      g['noDeadline'] = false;
    }
  }
  return g;
}

/// Applies a manual patch (same keys as the backend: departureLocal/Day, noDeadline, clear …).
Map<String, dynamic> mergePatch(Map<String, dynamic> goal, Map<String, dynamic> p, DateTime now) {
  final g = Map<String, dynamic>.from(goal);
  for (final e in p.entries) {
    switch (e.key) {
      case 'clear':
        for (final k in (e.value as List? ?? const [])) {
          g.remove(k);
        }
      case 'departureLocal':
        final hhmm = e.value as String;
        final res = resolveClock(hhmm, (p['departureDay'] as String?) ?? 'unspecified', DateTime(now.year, now.month, now.day, now.hour, now.minute));
        final t = res.time ?? (res.options.isNotEmpty ? res.options.first : null);
        if (t != null) g['departureAtMs'] = t.millisecondsSinceEpoch;
        g['noDeadline'] = false;
      case 'departureDay':
        break;
      case 'noDeadline':
        g['noDeadline'] = e.value == true;
        if (e.value == true) g.remove('departureAtMs');
      default:
        g[e.key] = e.value;
    }
  }
  return g;
}

Map<String, dynamic> _field(Object? value, String source, {String? label}) => {
      'value': value,
      'source': source,
      'label': ?label,
    };

/// Builds a planner response (backend JSON shape) from [goal], computed on the phone.
Map<String, dynamic> localPlannerResponse(Map<String, dynamic> goal, LocalPlannerContext c) {
  final ar = (goal['language'] ?? c.lang) == 'ar';
  double? d(String k) => (goal[k] as num?)?.toDouble();
  final cap = d('batteryCapacityKwh') ?? c.defaultCapacityKwh;
  final start = d('currentSocPct');
  final target = d('targetSocPct');
  final eff = d('efficiencyPct') ?? c.efficiencyPct;
  final amps = d('chargerSettingA') ?? 16;
  final powerKw = d('chargingPowerKw') ?? amps * nominalVoltageV / 1000;
  final dep = (goal['departureAtMs'] as num?)?.toInt();

  final inputs = <String, dynamic>{
    'currentSocPct': start == null ? _field(null, 'MISSING') : _field(start, 'USER'),
    'targetSocPct': target == null ? _field(null, 'MISSING') : _field(target, 'USER'),
    'batteryCapacityKwh': d('batteryCapacityKwh') != null
        ? _field(cap, 'USER')
        : (cap != null ? _field(cap, 'PROFILE') : _field(null, 'MISSING')),
    'chargingPowerKw': _field(powerKw, d('chargingPowerKw') != null ? 'USER' : 'ASSUMED',
        label: '${amps.toStringAsFixed(0)} A × ${nominalVoltageV.toStringAsFixed(0)} V'),
    'efficiencyPct': eff == null ? _field(assumedChargingEfficiencyPct, 'ASSUMED') : _field(eff, 'USER'),
  };

  final questions = <Map<String, dynamic>>[
    if (start == null)
      {'field': 'currentSocPct', 'question': ar ? 'نسبة البطارية الآن كام؟ (من شاشة العربية)' : 'What is the battery % now? (from the car display)', 'suggestion': 30},
    if (target == null) {'field': 'targetSocPct', 'question': ar ? 'عايز توصل لكام في المية؟' : 'What battery % do you want?', 'suggestion': 80},
    if (cap == null) {'field': 'batteryCapacityKwh', 'question': ar ? 'سعة البطارية كام كيلوواط ساعة؟' : 'What is the usable battery capacity (kWh)?', 'suggestion': 40},
  ];
  final base = <String, dynamic>{
    'ok': true,
    'goal': goal,
    'inputs': inputs,
    'notes': [ar ? 'محسوبة على الهاتف (تحقق محلي) — بدون السيرفر.' : 'Computed on the phone (validated locally) — no server.'],
    'questions': questions,
    'ai': {'status': 'offline'},
    'telemetry': {'freshness': 'NONE', 'provenance': 'SIMULATED'},
    'source': 'LOCAL',
  };
  if (questions.isNotEmpty) return base;

  final s = ScenarioInputs(
    capacityKwh: cap,
    startSocPct: start,
    targetSocPct: target,
    efficiencyPct: eff,
    powerSource: PowerSource.manual,
    manualPowerKw: powerKw,
    departureMin: dep == null ? null : DateTime.fromMillisecondsSinceEpoch(dep).hour * 60 + DateTime.fromMillisecondsSinceEpoch(dep).minute,
  );
  final rate = c.tariff.marginalRate(c.monthToDateKwh);
  final ctx = ScenarioContext(
    nowMs: c.now.millisecondsSinceEpoch,
    tzOffsetMin: c.now.timeZoneOffset.inMinutes,
    voltageV: nominalVoltageV,
    chargerLimitA: 20,
    tariff: TwinTariff.flat(rate, currency: 'EGP', note: 'Marginal rate of the current monthly bracket (tiered tariff, not time-of-use).'),
  );
  final e = evaluateScenario(s, ctx);
  if (!e.ready) {
    return {
      ...base,
      'invalid': [for (final x in [...e.errors, ...e.missing]) {'message': x}],
    };
  }
  final cmp = e.comparison!;
  final targetWh = e.input!.targetWh;
  final scenarios = [
    for (final r in cmp.results)
      {
        'id': r.strategy.wire,
        'feasible': r.feasible,
        'reason': r.reason,
        'startMs': r.startMs,
        'completionMs': r.completionMs,
        'earliestMs': r.earliestMs,
        'latestMs': r.latestMs,
        'worstCaseFeasible': r.worstCaseFeasible,
        'chargingMinutes': r.chargingMinutes,
        'energyWh': targetWh,
        'deliveredWh': r.deliveredWh,
        'estimatedCost': r.estimatedCost,
        'currency': r.currency ?? 'EGP',
        'targetSocPct': target,
        'basis': 'USER',
        'violations': r.violations,
        'warnings': r.warnings,
        'assumptions': r.assumptions,
      },
  ];
  final rec = cmp.recommended;
  final recResult = rec == null ? null : cmp.of(rec);
  return {
    ...base,
    'plan': {
      'scenarios': scenarios,
      'recommendedId': rec?.wire,
      'targetFeasible': recResult?.feasible ?? false,
      'target': {'socPct': target, 'energyAtWallWh': targetWh, 'batteryEnergyKwh': cap! * (target! - start!) / 100},
      'deadlineMs': dep,
      'objective': ar ? 'جاهزة في الميعاد بأقل مخاطرة' : 'Ready on time with the least risk',
      'tariffNote': ar
          ? 'التعريفة المصرية بالشرائح الشهرية، ليست بوقت الاستخدام.'
          : 'Egyptian tariff is tiered by monthly consumption, not time-of-use.',
      'assumptions': e.assumptions,
      'alternatives': const [],
    },
    'explanation': {
      'text': const OfflineSmartChargeAi().explainScenario(e, s,
          lang: ar ? 'ar' : 'en', time: c.time, facts: AiFacts(tariff: c.tariff, monthToDateKwh: c.monthToDateKwh)),
      'source': 'OFFLINE_AI',
    },
  };
}
