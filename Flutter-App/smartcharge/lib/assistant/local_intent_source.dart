import 'dart:async';

// Offline natural-language goal parser (2026-11-17).
//
// Until now a typed goal ("عايز العربية تكون جاهزة الساعة 7 الصبح") only worked
// through the backend's Gemini extraction; without GEMINI_API_KEY (the current
// live state) the assistant fell back to the manual form. This deterministic,
// rule-based parser turns Egyptian-Arabic / Arabic / English goals into the
// SAME validated [IntentResponse] the backend returns, so the planner works
// fully offline. It is not a language model: it only understands the patterns
// below, and anything it cannot ground is left for the controller to ask.
//
// Like the cloud source it is data only: it never executes, never starts
// charging and never touches a physical command path (import-isolated).
//
// Pure Dart.

import 'assistant_intent.dart';
import 'goal.dart';
import 'intent_source.dart';

class LocalIntentSource implements IntentSource {
  const LocalIntentSource();

  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async =>
      IntentOk(parse(message, pending: pending));

  /// Synchronous core (tests).
  static IntentResponse parse(String message, {List<GoalField> pending = const []}) {
    final raw = message.trim();
    final lang = RegExp(r'[؀-ۿ]').hasMatch(raw) ? 'ar' : 'en';
    final t = _normalise(raw);
    final invalid = <SlotIssue>[];

    double? inRange(String field, double? v, double lo, double hi) {
      if (v == null) return null;
      if (v < lo || v > hi) {
        invalid.add(SlotIssue(field, v, 'out of range $lo-$hi'));
        return null;
      }
      return v;
    }

    // ── Kind ──
    final kind = _kind(t);
    final event = kind == AssistantIntentKind.simulateEvent ? _event(t) : null;

    // ── Percentages (SoC) ──
    double? current, target;
    final pct = RegExp(r'(\d{1,3}(?:\.\d+)?)\s*%').allMatches(t).toList();
    final fromTo = RegExp(r'(?:from|من)\s*(\d{1,3}(?:\.\d+)?)\s*%?\s*(?:to|ل|الى|لحد|لغاية)\s*(\d{1,3}(?:\.\d+)?)\s*%').firstMatch(t);
    if (fromTo != null) {
      current = double.parse(fromTo.group(1)!);
      target = double.parse(fromTo.group(2)!);
    } else if (pct.length >= 2) {
      current = double.parse(pct[0].group(1)!);
      target = double.parse(pct[1].group(1)!);
    } else if (pct.length == 1) {
      final v = double.parse(pct[0].group(1)!);
      final before = t.substring(0, pct[0].start);
      final targetCue = RegExp(r'(to|until|reach|target|عايز|عاوز|ل\s*$|لحد|لغاية|الى|توصل|توصل ل|تبقى|تكون)\s*\S*\s*$').hasMatch(before);
      final currentCue = RegExp(r'(now|currently|at|is|دلوقتي|فيها|البطاريه|البطارية|الشحن|حاليا|عندي)\s*\S*\s*$').hasMatch(before);
      if (currentCue && !targetCue) {
        current = v;
      } else {
        target = v;
      }
    }

    // ── kWh: capacity vs energy to add ──
    double? capacity, addKwh;
    for (final m in RegExp(r'(\d{1,3}(?:\.\d+)?)\s*(kwh|kw h|كيلو ?وا[تط] ?ساعه|كيلو ?وا[تط]|ك\.?و\.?س)').allMatches(t)) {
      final v = double.parse(m.group(1)!);
      final ctx = t.substring((m.start - 25).clamp(0, t.length), (m.end + 20).clamp(0, t.length));
      if (RegExp(r'battery|capacity|pack|بطاريه|بطارية|سعه|سعة').hasMatch(ctx)) {
        capacity ??= v;
      } else if (RegExp(r'add|charge|need|اشحن|زود|محتاج|عايز').hasMatch(ctx)) {
        addKwh ??= v;
      } else if (current != null || target != null) {
        capacity ??= v;
      } else {
        addKwh ??= v;
      }
    }

    // ── Charger setting (A) ──
    double? amps;
    final a = RegExp(r'(\d{1,2}(?:\.\d+)?)\s*(a\b|amp|amps|ampere|امبير|أمبير)').firstMatch(t);
    if (a != null) amps = double.parse(a.group(1)!);

    // ── Deadline ──
    String? deadline;
    var ambiguous = false;
    var day = 'unspecified';
    if (RegExp(r'tomorrow|بكره|بكرة|غدا|بكرا').hasMatch(t)) day = 'tomorrow';
    if (RegExp(r'today|tonight|النهارده|النهاردة|الليله دي|اليوم').hasMatch(t)) day = 'today';
    final noDeadline = RegExp(r'no deadline|no rush|anytime|مش مستعجل|مفيش ميعاد|اي وقت|أي وقت').hasMatch(t);
    final tm = RegExp(
      // A number followed by %, kWh, kW or A is a quantity, never a clock time
      // ("battery is at 10%" must not become a 10 o'clock deadline).
      r'(?:by|at|before|until|ready|الساعه|الساعة|قبل|على|لحد|الساعه\s*)\s*(\d{1,2})(?::(\d{2}))?(?![\d.]|\s*(?:%|٪|kwh|kw|كيلو|amps?|a(?=\s|$|[,;])|امبير|أمبير))\s*(am|pm|a\.m\.|p\.m\.)?'
      r'|(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)'
      r'|(\d{1,2})(?::(\d{2}))?\s*(?=الصبح|صباحا|بالليل|مساء|المسا|بليل|العصر|الضهر|الظهر|الفجر)',
    ).firstMatch(t);
    if (tm != null && !noDeadline) {
      final hStr = tm.group(1) ?? tm.group(4) ?? tm.group(7);
      final mStr = tm.group(2) ?? tm.group(5) ?? tm.group(8);
      final ampm = tm.group(3) ?? tm.group(6);
      var h = int.parse(hStr!);
      final mi = mStr == null ? 0 : int.parse(mStr);
      final after = t.substring(tm.end);
      final am = (ampm != null && ampm.startsWith('a')) ||
          RegExp(r'^\s*(الصبح|صباحا|الفجر|في الصبح|in the morning|morning)').hasMatch(after) ||
          RegExp(r'morning|الصبح|صباحا').hasMatch(t) && !RegExp(r'pm|evening|night|بالليل|مساء').hasMatch(t);
      final pm = (ampm != null && ampm.startsWith('p')) ||
          RegExp(r'^\s*(بالليل|بليل|مساء|المسا|العصر|بعد الضهر|بعد الظهر|in the evening|tonight|at night|pm)').hasMatch(after) ||
          RegExp(r'evening|tonight|بالليل|مساء|المسا').hasMatch(t);
      if (h <= 23 && mi <= 59) {
        if (h <= 12 && pm && !am) {
          h = h == 12 ? 12 : h + 12;
        } else if (h == 12 && am) {
          h = 0;
        } else if (h >= 1 && h <= 12 && !am && !pm) {
          ambiguous = true;
        }
        deadline = '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
      } else {
        invalid.add(SlotIssue('deadlineTime', '$hStr:${mStr ?? '00'}', 'not a clock time'));
      }
    }

    final slots = IntentSlots(
      currentSocPct: inRange('currentSocPct', current, GoalLimits.socMin, GoalLimits.socMax),
      targetSocPct: inRange('targetSocPct', target, GoalLimits.socMin, GoalLimits.socMax),
      batteryCapacityKwh: inRange('batteryCapacityKwh', capacity, GoalLimits.capacityMin, GoalLimits.capacityMax),
      targetKwh: inRange('targetKwh', addKwh, GoalLimits.targetKwhMin, GoalLimits.targetKwhMax),
      chargerSettingA: inRange('chargerSettingA', amps, GoalLimits.chargerMinA, GoalLimits.chargerMaxA),
      deadlineTime: deadline,
      deadlineDay: day,
      deadlineAmPmAmbiguous: ambiguous,
      noDeadline: noDeadline,
    );

    var k = kind;
    if (k != AssistantIntentKind.simulateEvent && k != AssistantIntentKind.explain && slots.isEmpty && invalid.isEmpty) {
      k = AssistantIntentKind.clarify;
    }
    if (k == AssistantIntentKind.simulateEvent && event == null) k = AssistantIntentKind.clarify;
    return IntentResponse(
      AssistantIntent(
        kind: k,
        language: lang,
        slots: slots,
        event: event,
        explainTopic: k == AssistantIntentKind.explain ? _topic(t) : null,
      ),
      invalid: invalid,
    );
  }

  /// Lower case, Arabic-Indic digits → ASCII, Arabic comma/percent, alef/ya/ta-marbuta folding.
  static String _normalise(String s) {
    var t = s.toLowerCase();
    t = t.replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m.group(0)!.codeUnitAt(0) - 0x0660}');
    t = t.replaceAllMapped(RegExp('[۰-۹]'), (m) => '${m.group(0)!.codeUnitAt(0) - 0x06F0}');
    t = t.replaceAll('٪', '%').replaceAll('،', ',').replaceAll('٫', '.');
    t = t.replaceAll(RegExp('[أإآ]'), 'ا').replaceAll('ى', 'ي').replaceAll('ة', 'ه');
    return t.replaceAll(RegExp(r'\s+'), ' ');
  }

  static AssistantIntentKind _kind(String t) {
    if (RegExp(r'simulate|simulation|حاكي|محاكاه|جرب انقطاع|اعمل محاكاه').hasMatch(t)) return AssistantIntentKind.simulateEvent;
    if (RegExp(r'^(why|explain)|\bwhy\b|ليه|اشرح|وضح').hasMatch(t)) return AssistantIntentKind.explain;
    if (RegExp(r'compare|vs\b|versus|قارن|مقارنه|احسن ولا').hasMatch(t)) return AssistantIntentKind.comparePlans;
    if (RegExp(r'cost|price|how much|egp|pound|تكلفه|هتكلف|بكام|كام جنيه|سعر|فلوس').hasMatch(t)) return AssistantIntentKind.estimateCost;
    if (RegExp(r'possible|feasible|can i|will it|enough time|ينفع|هيلحق|هتلحق|ممكن|يكفي|هيكفي').hasMatch(t)) {
      return AssistantIntentKind.checkFeasibility;
    }
    return AssistantIntentKind.setGoal;
  }

  static SimEventRequest? _event(String t) {
    if (RegExp(r'telemetry|connection|wifi|انقطاع|النت|الاتصال').hasMatch(t)) return SimEventRequest.telemetryLoss;
    if (RegExp(r'stale|قديمه').hasMatch(t)) return SimEventRequest.staleData;
    if (RegExp(r'peak|house load|حمل|الحمل|التكييف').hasMatch(t)) return SimEventRequest.housePeakLoad;
    if (RegExp(r'low voltage|voltage|الجهد|الفولت').hasMatch(t)) return SimEventRequest.lowVoltage;
    if (RegExp(r'noise|noisy|تشويش').hasMatch(t)) return SimEventRequest.noisySensors;
    return null;
  }

  static ExplainTopic _topic(String t) {
    if (RegExp(r'cost|price|تكلفه|سعر|فلوس').hasMatch(t)) return ExplainTopic.cost;
    if (RegExp(r"can't|cannot|not possible|مش هيلحق|مستحيل|مينفعش").hasMatch(t)) return ExplainTopic.infeasibility;
    if (RegExp(r'assum|افتراض').hasMatch(t)) return ExplainTopic.assumptions;
    return ExplainTopic.plan;
  }
}

/// Uses [primary] (backend Gemini) when it answers; on any failure — not
/// paired, no API key, quota, network — falls back to the deterministic
/// [LocalIntentSource]. [lastSource] tells the UI which one answered.
class FallbackIntentSource implements IntentSource {
  FallbackIntentSource({
    required this.primary,
    this.fallback = const LocalIntentSource(),
    this.primaryTimeout = const Duration(seconds: 20),
  });
  final IntentSource? primary;
  final IntentSource fallback;

  /// Upper bound for the cloud (Gemini) call; on timeout or any error the
  /// offline parser answers instead (final delivery audit, 2026-11-17).
  final Duration primaryTimeout;

  /// 'cloud' | 'local' (null before the first message).
  String? lastSource;
  String? lastPrimaryFailure;

  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async {
    final p = primary;
    if (p != null) {
      IntentOutcome out;
      try {
        out = await p.extract(message, pending: pending, tzOffsetMin: tzOffsetMin).timeout(primaryTimeout);
      } on TimeoutException {
        out = const IntentFailed('TIMEOUT');
      } catch (_) {
        out = const IntentFailed('ERROR');
      }
      if (out is IntentOk) {
        lastSource = 'cloud';
        return out;
      }
      lastPrimaryFailure = (out as IntentFailed).code;
    }
    lastSource = 'local';
    return fallback.extract(message, pending: pending, tzOffsetMin: tzOffsetMin);
  }
}
