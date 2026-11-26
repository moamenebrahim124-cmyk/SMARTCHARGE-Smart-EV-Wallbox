// AI charging assistant — conversation state, intent → fixed function
// mapping, plan approval and VIRTUAL execution.
//
// Rules enforced here:
// * Each validated intent maps to ONE deterministic function (planCharging,
//   checkGoal, explainTopic, eventProposal). Model text is never shown and
//   never invokes anything.
// * Execution needs a [PlanApproval] / [EventApproval], which only the
//   explicit buttons of the confirmation UI create. Chat text — including
//   "yes", "approve", "start" — can never produce one.
// * The only execution target is a [VirtualWallboxControl] (the Simulator).
//   There is no reference to the app's wallbox state controller, the ESP32 / cloud
//   services or the physical command gate (test/assistant_isolation_test.dart).

import 'package:flutter/foundation.dart';

import '../ai/ai_answer.dart';
import '../ai/offline_ai.dart';
import '../simulator/virtual_wallbox_service.dart';
import 'assistant_intent.dart';
import 'assistant_text.dart';
import 'capability_limits.dart';
import 'charging_planner.dart';
import 'goal.dart';
import 'intent_source.dart';
import 'local_intent_source.dart';
import 'sim_bridge.dart';

enum TurnRole { user, assistant }

enum TurnKind { text, questions, plan, notice, event, execution }

class AssistantTurn {
  const AssistantTurn(this.role, this.kind, this.text, this.lang,
      {this.questions = const [], this.timeOptions = const [], this.event, this.offerForm = false, this.source});
  final TurnRole role;
  final TurnKind kind;
  final String text;

  /// 'en' | 'ar' — Arabic turns render right-to-left.
  final String lang;
  final List<GoalField> questions;

  /// Quick replies for an ambiguous time (set the value without the AI).
  final List<DateTime> timeOptions;
  final SimEventRequest? event;
  final bool offerForm;

  /// Who produced an assistant turn (badge): Gemini or the Offline AI. Null
  /// for fixed system notices.
  final AiSource? source;
}

/// Created ONLY by the confirmation screen's approve button.
class PlanApproval {
  PlanApproval._(this.optionId, this.fingerprint, this.issuedAt);
  final String optionId;
  final String fingerprint;
  final DateTime issuedAt;
  bool _used = false;
}

/// Created ONLY by an event card's "Run in Simulator" button.
class EventApproval {
  EventApproval._(this.event, this.issuedAt);
  final SimEventRequest event;
  final DateTime issuedAt;
  bool _used = false;
}

enum ExecutionRejection { noPlan, staleApproval, approvalUsed, approvalExpired, notSimulatorMode, simulatorRefused }

class ExecutionOutcome {
  const ExecutionOutcome.ok() : rejection = null;
  const ExecutionOutcome.rejected(ExecutionRejection this.rejection);
  final ExecutionRejection? rejection;
  bool get ok => rejection == null;
}

/// The plan running in the Simulator.
class AssistantExecution {
  const AssistantExecution(this.plan, this.result, this.approvedAt);
  final PlanOption plan;
  final PlanResult result;
  final DateTime approvedAt;
}

class AssistantController extends ChangeNotifier {
  AssistantController({
    required this.intents,
    required this.contextFor,
    required this.simulator,
    this.answerer,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Free-form questions (tariff, 650 kWh cliff, faults, Edge-AI, what-if…):
  /// Gemini when available, else the Offline AI (Demo Mode). Answers are text
  /// only — they never execute anything.
  final Future<AiAnswer> Function(String question)? answerer;

  /// null = no AI configured (manual form only).
  final IntentSource? intents;

  /// Plan context at a given time (Simulator scenario, tariff, billing day).
  final PlanContext Function(DateTime now) contextFor;

  /// The Simulator, or null when the app is not in simulator mode.
  final VirtualWallboxControl? Function() simulator;
  final DateTime Function() _clock;

  static const approvalTtl = Duration(minutes: 5);

  final List<AssistantTurn> turns = [];
  GoalDraft goal = const GoalDraft();
  AssistantIntentKind kind = AssistantIntentKind.setGoal;
  List<GoalField> pending = const [];
  PlanResult? result;
  String? selectedId;
  SimEventRequest? proposedEvent;
  AssistantExecution? execution;
  String lang = 'en';
  bool busy = false;

  /// Last AI failure code; [aiUnavailable] keeps the manual-form notice up.
  String? aiFailure;
  bool aiUnavailable = false;

  /// Count of runs started in the Simulator (tests / audit).
  int executions = 0;
  final List<String> log = [];

  DateTime _now() {
    final t = _clock();
    return DateTime(t.year, t.month, t.day, t.hour, t.minute);
  }

  PlanOption? get selected => selectedId == null ? null : result?.option(selectedId!);
  bool get simulatorAvailable => simulator() != null;

  /// Source stamped on the assistant turns of the message being handled.
  AiSource? _source;

  void _say(TurnKind k, String text, {List<GoalField> q = const [], List<DateTime> times = const [], SimEventRequest? event, bool form = false}) =>
      turns.add(AssistantTurn(TurnRole.assistant, k, text, lang,
          questions: q, timeOptions: times, event: event, offerForm: form, source: k == TurnKind.notice ? null : _source));

  /// A question for the Q&A engine rather than a charging goal: no goal data
  /// in it, no goal question pending, and a known Q&A topic.
  bool _isQuestion(String t) {
    if (answerer == null || pending.isNotEmpty) return false;
    if (RegExp(r'[%٪]|kwh|كيلوواط|[0-9٠-٩]{1,2}\s*(:|am|pm|ص|م)|الساعه|الساعة|الصبح|بالليل', caseSensitive: false).hasMatch(t)) {
      return false;
    }
    final topic = OfflineSmartChargeAi.topicOf(t);
    return switch (topic) {
      AiTopic.cliff || AiTopic.tariff || AiTopic.fault || AiTopic.edgeAi || AiTopic.sensor || AiTopic.greeting || AiTopic.help ||
      AiTopic.cannotDo || AiTopic.whatIf || AiTopic.cheapest || AiTopic.fastest || AiTopic.status => true,
      AiTopic.cost || AiTopic.why => result == null,
      _ => false,
    };
  }

  /// Retry the last user message (after an error).
  Future<void> retryLast() async {
    final last = turns.lastWhere((t) => t.role == TurnRole.user, orElse: () => const AssistantTurn(TurnRole.user, TurnKind.text, '', 'en'));
    if (last.text.isEmpty) return;
    await send(last.text);
  }

  static String detectLanguage(String s) => RegExp(r'[؀-ۿ]').hasMatch(s) ? 'ar' : 'en';

  static const _approvalTokens = {
    'yes', 'yeah', 'yep', 'ok', 'okay', 'sure', 'approve', 'approved', 'approves', 'confirm', 'confirmed', 'go', 'start', 'run',
    'do', 'execute', 'نعم', 'اه', 'أيوه', 'ايوه', 'موافق', 'ابدأ', 'ابدا', 'يلا', 'تمام', 'اوكي', 'نفذ', 'شغل',
  };
  static const _fillerTokens = {'it', 'now', 'please', 'the', 'plan', 'charging', 'ahead', 'لو', 'سمحت', 'الآن', 'دلوقتي', 'الخطة'};

  /// The whole message is an approval ("yes", "ok do it", "موافق ابدأ") — not a new request.
  static bool looksLikeApproval(String t) {
    final tokens = t.toLowerCase().split(RegExp(r'[\s.,!?،؟]+')).where((x) => x.isNotEmpty).toList();
    return tokens.isNotEmpty &&
        tokens.any(_approvalTokens.contains) &&
        tokens.every((x) => _approvalTokens.contains(x) || _fillerTokens.contains(x));
  }

  static final _bareNumber = RegExp(r'^\s*([0-9٠-٩]+(?:[.,٫][0-9٠-٩]+)?)\s*(%|٪|kwh|كيلوواط ساعة|a|amp|amps|أمبير)?\s*$', caseSensitive: false);

  static double? _parseNumber(String s) {
    final m = _bareNumber.firstMatch(s);
    if (m == null) return null;
    final digits = m.group(1)!.replaceAllMapped(RegExp('[٠-٩]'), (d) => '${d.group(0)!.codeUnitAt(0) - 0x0660}').replaceAll(RegExp('[,٫]'), '.');
    return double.tryParse(digits);
  }

  // ───────────────────────── Chat ─────────────────────────

  /// One user message. Never executes anything.
  Future<void> send(String text) async {
    final t = text.trim();
    if (t.isEmpty || busy) return;
    lang = detectLanguage(t);
    turns.add(AssistantTurn(TurnRole.user, TurnKind.text, t, lang));

    // A chat "yes" is not an approval: approval is a button on the confirmation screen.
    if ((result != null || proposedEvent != null) && looksLikeApproval(t)) {
      log.add('chat approval ignored: "$t"');
      _say(TurnKind.notice, lang == 'ar'
          ? 'الموافقة لا تتم من المحادثة. افتح "مراجعة وموافقة" واضغط زر الموافقة — التنفيذ في المحاكي فقط.'
          : 'Approval is not done in chat. Open "Review & approve" and press the approve button — it runs in the Simulator only.');
      notifyListeners();
      return;
    }
    // Capability questions get the fixed hardware facts, never an AI answer.
    final limits = capabilityAnswer(t, lang);
    if (limits != null) {
      log.add('capability question answered locally');
      _source = AiSource.offline;
      _say(TurnKind.text, limits);
      notifyListeners();
      return;
    }
    if (_isQuestion(t)) {
      busy = true;
      notifyListeners();
      AiAnswer a;
      try {
        a = await answerer!(t);
      } catch (_) {
        a = AiAnswer(const OfflineSmartChargeAi().answer(t, const AiFacts(), lang: lang).text, AiSource.offline, lang: lang);
      }
      busy = false;
      log.add('question answered by ${a.source.badge}');
      _source = a.source;
      _say(TurnKind.text, a.text);
      notifyListeners();
      return;
    }
    // A bare number answers the one pending numeric question without the AI.
    final n = _parseNumber(t);
    final numericPending = pending.where((f) => f != GoalField.deadline && f != GoalField.compareStart).toList();
    if (n != null && numericPending.length == 1) {
      _setField(numericPending.single, n);
      _advance();
      notifyListeners();
      return;
    }

    final src = intents;
    if (src == null) {
      _aiFailed('AI_UNAVAILABLE');
      notifyListeners();
      return;
    }
    busy = true;
    notifyListeners();
    final out = await src.extract(t, pending: pending, tzOffsetMin: _clock().timeZoneOffset.inMinutes);
    busy = false;
    final via = src is FallbackIntentSource ? src.lastSource : null;
    _source = via == 'cloud' ? AiSource.gemini : AiSource.offline;
    switch (out) {
      case IntentFailed(:final code):
        _aiFailed(code, unavailable: out.unavailable);
      case IntentOk(:final response):
        aiFailure = null;
        aiUnavailable = false;
        _handle(response);
    }
    notifyListeners();
  }

  void _aiFailed(String code, {bool unavailable = true}) {
    aiFailure = code;
    aiUnavailable = unavailable || code == 'AI_UNAVAILABLE';
    log.add('ai failed: $code');
    _say(TurnKind.notice, aiNotice(code, lang), form: true);
  }

  void _handle(IntentResponse r) {
    final i = r.intent;
    lang = i.language;
    final problems = <String>[];
    for (final u in r.unverified) {
      final f = _wireField(u.field);
      if (f != null) problems.add(goalErrorText(GoalError(f, GoalErrorCode.unverified), lang));
    }
    for (final v in r.invalid) {
      final f = _wireField(v.field);
      if (f != null) problems.add(goalErrorText(_rangeError(f, v.value), lang));
    }
    final timeOptions = _merge(i.slots, problems);
    log.add('intent ${i.kind.wire}');

    switch (i.kind) {
      case AssistantIntentKind.simulateEvent:
        proposedEvent = i.event;
        _say(TurnKind.event, eventProposal(i.event!, lang), event: i.event);
        return;
      case AssistantIntentKind.explain:
        if (problems.isNotEmpty) _say(TurnKind.text, problems.join('\n'));
        _say(TurnKind.text, explainTopic(i.explainTopic, result, lang));
        return;
      case AssistantIntentKind.clarify:
        break; // keep the current goal kind; ask for what is missing below
      default:
        kind = i.kind;
    }
    _advance(problems: problems, timeOptions: timeOptions);
  }

  static GoalField? _wireField(String w) => switch (w) {
        'deadlineTime' => GoalField.deadline,
        'compareStartTime' => GoalField.compareStart,
        _ => GoalField.fromWire(w),
      };

  static GoalError _rangeError(GoalField f, Object? v) {
    final (lo, hi, unit) = switch (f) {
      GoalField.currentSocPct || GoalField.targetSocPct => (GoalLimits.socMin, GoalLimits.socMax, '%'),
      GoalField.batteryCapacityKwh => (GoalLimits.capacityMin, GoalLimits.capacityMax, 'kWh'),
      GoalField.targetKwh => (GoalLimits.targetKwhMin, GoalLimits.targetKwhMax, 'kWh'),
      _ => (GoalLimits.chargerMinA, GoalLimits.chargerMaxA, 'A'),
    };
    return GoalError(f, GoalErrorCode.outOfRange, value: v, min: lo, max: hi, unit: unit);
  }

  /// Merge extracted slots into the goal. Returns time choices to ask about.
  List<DateTime> _merge(IntentSlots s, List<String> problems) {
    final now = _now();
    var g = goal;
    if (s.currentSocPct != null) g = g.copyWith(currentSocPct: () => s.currentSocPct);
    if (s.targetSocPct != null) g = g.copyWith(targetSocPct: () => s.targetSocPct);
    if (s.batteryCapacityKwh != null) g = g.copyWith(batteryCapacityKwh: () => s.batteryCapacityKwh);
    if (s.targetKwh != null) g = g.copyWith(targetKwh: () => s.targetKwh);
    if (s.chargerSettingA != null) g = g.copyWith(chargerSettingA: () => s.chargerSettingA);
    if (s.noDeadline) g = g.copyWith(deadline: () => null, noDeadline: true);
    var options = const <DateTime>[];
    if (s.deadlineTime != null) {
      final res = resolveClock(s.deadlineTime!, s.deadlineDay, now, ambiguous: s.deadlineAmPmAmbiguous);
      if (res.time != null) {
        g = g.copyWith(deadline: () => res.time, noDeadline: false);
      } else if (res.options.isNotEmpty) {
        options = res.options;
      } else {
        problems.add(goalErrorText(const GoalError(GoalField.deadline, GoalErrorCode.deadlinePassed), lang));
      }
    }
    if (s.compareStartTime != null) {
      final res = resolveClock(s.compareStartTime!, 'unspecified', now);
      if (res.time != null) g = g.copyWith(compareStart: () => res.time);
    }
    goal = g;
    return options;
  }

  void _setField(GoalField f, double v) {
    goal = switch (f) {
      GoalField.currentSocPct => goal.copyWith(currentSocPct: () => v),
      GoalField.targetSocPct => goal.copyWith(targetSocPct: () => v),
      GoalField.batteryCapacityKwh => goal.copyWith(batteryCapacityKwh: () => v),
      GoalField.targetKwh => goal.copyWith(targetKwh: () => v),
      GoalField.chargerSettingA => goal.copyWith(chargerSettingA: () => v),
      GoalField.deadline || GoalField.compareStart => goal,
    };
  }

  /// Validate → ask (≤ 2 questions) → or plan with the Digital Twin.
  void _advance({List<String> problems = const [], List<DateTime> timeOptions = const []}) {
    final now = _now();
    final check = checkGoal(goal, kind, now);
    final errs = [...problems, for (final e in check.errors) goalErrorText(e, lang)];
    // Clear the values that are wrong so the next answer replaces them.
    for (final e in check.errors) {
      goal = switch (e.field) {
        GoalField.targetSocPct => goal.copyWith(targetSocPct: () => null),
        GoalField.currentSocPct => goal.copyWith(currentSocPct: () => null),
        GoalField.batteryCapacityKwh => goal.copyWith(batteryCapacityKwh: () => null),
        GoalField.targetKwh => goal.copyWith(targetKwh: () => null),
        GoalField.chargerSettingA => goal.copyWith(chargerSettingA: () => null),
        GoalField.deadline => goal.copyWith(deadline: () => null),
        GoalField.compareStart => goal.copyWith(compareStart: () => null),
      };
    }
    final recheck = check.errors.isEmpty ? check : checkGoal(goal, kind, now);
    if (timeOptions.isNotEmpty) {
      pending = const [GoalField.deadline];
      _say(TurnKind.questions, [...errs, goalErrorText(const GoalError(GoalField.deadline, GoalErrorCode.ambiguousTime), lang)].join('\n'),
          q: pending, times: timeOptions);
      return;
    }
    if (!recheck.complete) {
      result = null;
      selectedId = null;
      pending = recheck.nextQuestions.isEmpty ? [for (final e in check.errors) e.field].take(2).toList() : recheck.nextQuestions;
      _say(TurnKind.questions, [...errs, for (final f in pending) fieldQuestion(f, lang)].join('\n'), q: pending);
      return;
    }
    pending = const [];
    final r = planCharging(goal, contextFor(now), compare: kind == AssistantIntentKind.comparePlans);
    result = r;
    selectedId = r.recommendedId ?? r.options.where((o) => o.feasible).map((o) => o.id).firstOrNull;
    log.add('planned ${r.options.map((o) => '${o.id}:${o.feasible}').join(',')}');
    _say(TurnKind.plan, [...errs, planExplanation(r, kind, lang)].join('\n'));
  }

  /// Quick reply: one of the offered times (no AI).
  void chooseDeadline(DateTime t) {
    goal = goal.copyWith(deadline: () => t, noDeadline: false);
    turns.add(AssistantTurn(TurnRole.user, TurnKind.text, hhmm(t), lang));
    _advance();
    notifyListeners();
  }

  /// Quick reply: no deadline.
  void chooseNoDeadline() {
    goal = goal.copyWith(deadline: () => null, noDeadline: true);
    turns.add(AssistantTurn(TurnRole.user, TurnKind.text, lang == 'ar' ? 'بدون موعد' : 'No deadline', lang));
    _advance();
    notifyListeners();
  }

  // ───────────────────────── Manual form (fallback) ─────────────────────────

  /// Same validation as the chat path (for inline form errors).
  GoalCheck checkManual(GoalDraft g, AssistantIntentKind k) => checkGoal(g, k, _now());

  /// Manual goal: same validation and the same Twin computation, no AI.
  void submitManual(GoalDraft g, AssistantIntentKind k, {String? language}) {
    lang = language ?? lang;
    goal = g;
    kind = k;
    turns.add(AssistantTurn(TurnRole.user, TurnKind.text, lang == 'ar' ? 'هدف من النموذج اليدوي' : 'Goal from the manual form', lang));
    log.add('manual ${k.wire}');
    _advance();
    notifyListeners();
  }

  void select(String id) {
    if (result?.option(id) == null) return;
    selectedId = id;
    notifyListeners();
  }

  void reset() {
    turns.clear();
    goal = const GoalDraft();
    kind = AssistantIntentKind.setGoal;
    pending = const [];
    result = null;
    selectedId = null;
    proposedEvent = null;
    notifyListeners();
  }

  // ───────────────────────── Approval + virtual execution ─────────────────────────

  /// Called by the confirmation screen's APPROVE button — and nothing else.
  PlanApproval approveFromConfirmationButton(String optionId) {
    final o = result?.option(optionId);
    log.add('approve button: $optionId');
    return PlanApproval._(optionId, o?.fingerprint ?? '', _clock());
  }

  /// Run the approved plan in the Simulator. Never touches real hardware.
  ExecutionOutcome execute(PlanApproval a) {
    ExecutionOutcome no(ExecutionRejection r) {
      log.add('execute rejected: ${r.name}');
      return ExecutionOutcome.rejected(r);
    }

    if (a._used) return no(ExecutionRejection.approvalUsed);
    if (_clock().difference(a.issuedAt) > approvalTtl) return no(ExecutionRejection.approvalExpired);
    final r = result;
    final o = r?.option(a.optionId);
    if (r == null || o == null) return no(ExecutionRejection.noPlan);
    if (o.fingerprint != a.fingerprint) return no(ExecutionRejection.staleApproval);
    final sim = simulator();
    if (sim == null) return no(ExecutionRejection.notSimulatorMode);
    a._used = true;
    final res = sim.runScenario(simConfigForPlan(o, r, sim.config), speed: 60);
    if (!res.ok) return no(ExecutionRejection.simulatorRefused);
    executions++;
    execution = AssistantExecution(o, r, _clock());
    log.add('executed ${o.id} in the Simulator');
    _say(TurnKind.execution, lang == 'ar'
        ? 'بدأ تنفيذ "${planTitle(o, lang)}" في المحاكي (60×). المتابعة مقارنة بتوقع التوأم الرقمي أدناه. ${virtualOnly(lang)}'
        : 'Running "${planTitle(o, lang)}" in the Simulator (60×). Progress vs the Digital Twin prediction is shown below. ${virtualOnly(lang)}');
    notifyListeners();
    return const ExecutionOutcome.ok();
  }

  /// Called by an event card's "Run in Simulator" button — and nothing else.
  EventApproval approveEventFromButton(SimEventRequest e) {
    log.add('event button: ${e.wire}');
    return EventApproval._(e, _clock());
  }

  ExecutionOutcome runEvent(EventApproval a) {
    if (a._used) return const ExecutionOutcome.rejected(ExecutionRejection.approvalUsed);
    if (_clock().difference(a.issuedAt) > approvalTtl) return const ExecutionOutcome.rejected(ExecutionRejection.approvalExpired);
    final sim = simulator();
    if (sim == null) return const ExecutionOutcome.rejected(ExecutionRejection.notSimulatorMode);
    a._used = true;
    sim.applyPreset(presetFor(a.event));
    executions++;
    execution = null;
    log.add('event ${a.event.wire} in the Simulator');
    _say(TurnKind.execution, lang == 'ar'
        ? 'بدأت محاكاة "${a.event.labelAr}". ${virtualOnly(lang)}'
        : 'Started "${a.event.labelEn}" in the Simulator. ${virtualOnly(lang)}');
    notifyListeners();
    return const ExecutionOutcome.ok();
  }
}
