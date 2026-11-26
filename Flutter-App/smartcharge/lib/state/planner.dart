import 'package:flutter/foundation.dart';

import '../core/utils/formatters.dart';
import '../l10n/l10n.dart';
import '../services/cloud/cloud_http.dart';
import '../twin/twin_run.dart';
import 'local_missions.dart';
import 'local_planner.dart';
import '../twin/scenario.dart';
import '../twin/twin_engine.dart';
import '../twin/twin_lab.dart';
import 'app_settings.dart';
import 'mission_control.dart';

// Client for the goal-based charging planner (cloud/lib/planner*.js).
// The backend owns every number: this state only displays what the twin
// computed, sends the user's words or field edits, and asks for approval.

Map<String, dynamic> _m(Object? o) => o is Map ? o.cast<String, dynamic>() : const {};
List<Map<String, dynamic>> _l(Object? o) => o is List ? o.map(_m).toList() : const [];
double? _d(Object? o) => o is num ? o.toDouble() : null;
DateTime? _t(Object? o) => o is num ? DateTime.fromMillisecondsSinceEpoch(o.toInt()) : null;

/// One input with where it came from.
@immutable
class GoalField {
  const GoalField(this.j);
  final Map<String, dynamic> j;
  double? get value => _d(j['value']);

  /// USER | PROFILE | MEASURED | HISTORY | ASSUMED | MISSING | NONE
  String get source => j['source'] as String? ?? 'MISSING';

  /// LIVE | UNCALIBRATED | SIMULATED (measured power only)
  String? get quality => j['quality'] as String?;
  String? get label => j['label'] as String?;
}

@immutable
class PlannerQuestion {
  const PlannerQuestion(this.j);
  final Map<String, dynamic> j;
  String get field => j['field'] as String? ?? '';
  String get question => j['question'] as String? ?? '';
  double? get suggestion => _d(j['suggestion']);
}

@immutable
class PlanScenario {
  const PlanScenario(this.j);
  final Map<String, dynamic> j;
  String get id => j['id'] as String? ?? '—';
  bool get feasible => j['feasible'] == true;
  String? get reason => j['reason'] as String?;
  DateTime? get start => _t(j['startMs']);
  DateTime? get completion => _t(j['completionMs']);
  DateTime? get earliest => _t(j['earliestMs']);
  DateTime? get latest => _t(j['latestMs']);
  bool get worstCaseFeasible => j['worstCaseFeasible'] == true;
  double? get chargingMinutes => _d(j['chargingMinutes']);
  double? get energyWh => _d(j['energyWh']);
  double? get deliveredWh => _d(j['deliveredWh']);
  double? get cost => _d(j['estimatedCost']);
  String? get currency => j['currency'] as String?;
  double? get targetSocPct => _d(j['targetSocPct']);
  String? get basis => j['basis'] as String?;
  List<String> get violations => (j['violations'] as List?)?.cast<String>() ?? const [];
  List<String> get warnings => (j['warnings'] as List?)?.cast<String>() ?? const [];
  List<String> get assumptions => (j['assumptions'] as List?)?.cast<String>() ?? const [];
}

@immutable
class ChargingPlan {
  const ChargingPlan(this.j);
  final Map<String, dynamic> j;
  List<PlanScenario> get scenarios => _l(j['scenarios']).map(PlanScenario.new).toList();
  String? get recommendedId => j['recommendedId'] as String?;
  bool get targetFeasible => j['targetFeasible'] == true;
  double? get maxReachableSocPct => _d(j['maxReachableSocPct']);
  double? get targetSocPct => _d(_m(j['target'])['socPct']);
  double? get energyAtWallWh => _d(_m(j['target'])['energyAtWallWh']);
  double? get batteryEnergyKwh => _d(_m(j['target'])['batteryEnergyKwh']);
  DateTime? get deadline => _t(j['deadlineMs']);
  String get objective => j['objective'] as String? ?? '';
  String get tariffNote => j['tariffNote'] as String? ?? '';
  List<String> get assumptions => (j['assumptions'] as List?)?.cast<String>() ?? const [];
  List<Map<String, dynamic>> get alternatives => _l(j['alternatives']);
  PlanScenario? scenario(String id) {
    for (final s in scenarios) {
      if (s.id == id) return s;
    }
    return null;
  }
}

enum TurnRole { user, assistant }

enum TurnKind { text, questions, plan, error, info }

@immutable
class PlannerTurn {
  const PlannerTurn(this.role, this.kind, this.text, {this.questions = const [], this.invalid = const []});
  final TurnRole role;
  final TurnKind kind;
  final String text;
  final List<PlannerQuestion> questions;
  final List<String> invalid;
}

/// Human wording of planner/backend reason codes.
String plannerError(int code, Map<String, dynamic>? j) => switch (j?['reason'] ?? j?['code']) {
      'AI_UNAVAILABLE' => 'The AI assistant is not configured on the server. You can still enter the goal manually.',
      'MODEL_QUOTA_EXHAUSTED' => 'The AI quota for today is used up. Enter the goal manually instead.',
      'MODEL_RATE_LIMITED' || 'RATE_LIMITED' => 'Too many requests. Wait a minute or enter the goal manually.',
      'MODEL_INVALID_OUTPUT' => 'The AI returned an unusable answer, so it was ignored. Try rephrasing or enter the goal manually.',
      'MODEL_TIMEOUT' || 'MODEL_UNREACHABLE' || 'MODEL_PROVIDER_ERROR' => 'The AI service is unavailable right now. Enter the goal manually.',
      'MODEL_REFUSED' => 'The AI declined the request.',
      'SCENARIO_NOT_FEASIBLE' => 'This scenario does not reach its target before departure, so it cannot be approved.',
      'INCOMPLETE_GOAL' => 'Some inputs are still missing.',
      'UNAUTHORIZED' => 'Not paired with the cloud. Pair in Settings → Connection.',
      final String r => r,
      _ => code == 0 ? 'Cloud unreachable. Check the internet connection.' : 'Request failed ($code).',
    };

class PlannerState extends ChangeNotifier {
  PlannerState({required this.settings, required this.http, this.missionControl, this.localMissions, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  /// Offline missions (Demo Mode): approvals of locally computed plans go here.
  final LocalMissionStore? localMissions;

  /// The current plan was computed on the phone (not paired / offline / AI off).
  bool offline = false;

  final AppSettings settings;
  final CloudHttp http;
  final MissionControlState? missionControl;
  final DateTime Function() _clock;

  static const timeout = Duration(seconds: 60);

  Map<String, dynamic> goal = {};
  Map<String, GoalField> inputs = const {};
  List<String> notes = const [];
  List<PlannerQuestion> questions = const [];
  ChargingPlan? plan;
  String? explanation;
  String explanationSource = 'COMPUTED';
  String aiStatus = 'not_used';
  String? telemetryFreshness;
  String? telemetryProvenance;
  final List<PlannerTurn> turns = [];
  bool busy = false;
  String? selectedId;
  String? approvalMessage;
  bool approving = false;

  bool get paired => (settings.cloudToken ?? '').isNotEmpty && settings.cloudUrl.isNotEmpty;
  bool get hasGoal => goal.keys.any((k) => k != 'asked' && k != 'language');
  PlanScenario? get selected => selectedId == null ? null : plan?.scenario(selectedId!);

  Uri _u(String path) {
    final base = Uri.parse(settings.cloudUrl);
    return base.replace(path: '${base.path.replaceAll(RegExp(r'/$'), '')}$path');
  }

  Future<(int, Map<String, dynamic>?)> _post(String path, Map<String, dynamic> body) async {
    try {
      return await http.request('POST', _u(path), bearer: settings.cloudToken, body: body, timeout: timeout);
    } catch (_) {
      return (0, null);
    }
  }

  int get _tz => _clock().timeZoneOffset.inMinutes;

  /// Natural-language turn (AI extraction on the server).
  Future<void> send(String text) async {
    final q = text.trim();
    if (q.isEmpty || busy) return;
    turns.add(PlannerTurn(TurnRole.user, TurnKind.text, q));
    await _call({'message': q, 'pendingQuestion': questions.isEmpty ? null : questions.first.question});
  }

  /// Field edits or answers without the AI (manual path).
  Future<void> patch(Map<String, dynamic> p, {String? echo}) async {
    if (busy) return;
    if (echo != null) turns.add(PlannerTurn(TurnRole.user, TurnKind.text, echo));
    await _call({'patch': p});
  }

  Future<void> _call(Map<String, dynamic> extra) async {
    approvalMessage = null;
    if (!paired) return _local(extra);
    busy = true;
    notifyListeners();
    final (code, j) = await _post('/api/app/planner', {'goal': goal, 'tzOffsetMin': _tz, ...extra}..removeWhere((k, v) => v == null));
    busy = false;
    final aiOff = j != null && const {'unavailable', 'failed'}.contains(_m(j['ai'])['status']) && extra['message'] != null;
    if (code != 200 || j == null || j['ok'] != true || aiOff) {
      // Server unreachable / AI not configured → plan on the phone instead of a dead end.
      return _local(extra);
    }
    offline = false;
    applyResponse(j);
  }

  /// Offline planner: parse + Digital Twin + Offline AI on the phone.
  void _local(Map<String, dynamic> extra) {
    final now = _clock();
    final msg = extra['message'] as String?;
    final p = extra['patch'];
    if (msg != null) goal = mergeMessage(goal, msg, now);
    if (p is Map<String, dynamic>) goal = mergePatch(goal, p, now);
    final j = localPlannerResponse(
      goal,
      LocalPlannerContext(
        now: now,
        tariff: settings.tariff,
        monthToDateKwh: missionControl?.cost?.snapshot.totalKwh ?? 0,
        defaultCapacityKwh: settings.vehicleCapacityKwh,
        efficiencyPct: settings.chargingEfficiencyPct,
        lang: settings.language == AppLanguage.ar ? 'ar' : 'en',
        time: (ms) => Fmt.time(DateTime.fromMillisecondsSinceEpoch(ms.round())),
      ),
    );
    offline = true;
    applyResponse(j);
  }

  /// The selected plan as a live run on the virtual wallbox (Simulation only).
  RunPlan? runPlanFor({PlanScenario? scenario}) {
    final s = scenario ?? selected;
    double? d(String k) => (goal[k] as num?)?.toDouble();
    final cap = d('batteryCapacityKwh') ?? inputs['batteryCapacityKwh']?.value;
    final start = d('currentSocPct');
    final target = s?.targetSocPct ?? d('targetSocPct');
    if (cap == null || start == null || target == null) return null;
    return RunPlan(
      capacityKwh: cap,
      startSocPct: start,
      targetSocPct: target,
      chargerSettingA: d('chargerSettingA') ?? ((d('chargingPowerKw') ?? 3.68) * 1000 / 230 >= 18 ? 20 : 16),
      start: s?.start,
      monthToDateKwh: missionControl?.cost?.snapshot.totalKwh ?? 180,
      tariff: settings.tariff,
      label: s == null ? 'Planner' : 'Planner · ${s.id}',
    );
  }

  /// Applies a planner response (separated from the network call for tests).
  @visibleForTesting
  void applyResponse(Map<String, dynamic> j) {
    goal = Map<String, dynamic>.from(_m(j['goal']));
    inputs = _m(j['inputs']).map((k, v) => MapEntry(k, GoalField(_m(v))));
    notes = (j['notes'] as List?)?.cast<String>() ?? const [];
    questions = _l(j['questions']).map(PlannerQuestion.new).toList();
    final ai = _m(j['ai']);
    aiStatus = ai['status'] as String? ?? 'not_used';
    final tel = _m(j['telemetry']);
    telemetryFreshness = tel['freshness'] as String?;
    telemetryProvenance = tel['provenance'] as String?;
    final invalid = _l(j['invalid']).map((x) => x['message'] as String? ?? '').where((s) => s.isNotEmpty).toList();
    if (aiStatus == 'unavailable' || aiStatus == 'failed') {
      turns.add(PlannerTurn(TurnRole.assistant, TurnKind.error, plannerError(0, ai)));
    }
    final p = j['plan'];
    if (p is Map) {
      plan = ChargingPlan(_m(p));
      final ex = _m(j['explanation']);
      explanation = ex['text'] as String?;
      explanationSource = ex['source'] as String? ?? 'COMPUTED';
      selectedId = plan!.recommendedId ?? (plan!.scenarios.where((s) => s.feasible).map((s) => s.id).firstOrNull);
      turns.add(PlannerTurn(TurnRole.assistant, TurnKind.plan, explanation ?? '', invalid: invalid));
    } else {
      plan = null;
      explanation = null;
      selectedId = null;
      if (questions.isNotEmpty || invalid.isNotEmpty) {
        turns.add(PlannerTurn(TurnRole.assistant, TurnKind.questions, '', questions: questions, invalid: invalid));
      }
    }
    notifyListeners();
  }

  void select(String id) {
    selectedId = id;
    notifyListeners();
  }

  /// Explicit user approval: the backend recomputes and creates a monitored mission. No command is sent.
  Future<bool> approve() async {
    final s = selected;
    if (s == null || !s.feasible || approving) return false;
    if (offline) {
      final rp = runPlanFor(scenario: s);
      final lm = localMissions;
      if (rp == null || lm == null) {
        approvalMessage = 'This plan cannot become a mission offline.';
        notifyListeners();
        return false;
      }
      lm.create(rp, title: rp.label, deadline: plan?.deadline, predictedCompletion: s.completion, predictedCostEgp: s.cost);
      approvalMessage = 'Mission created and validated locally (offline). Approve it under Missions to run it on the virtual wallbox.';
      notifyListeners();
      return true;
    }
    approving = true;
    notifyListeners();
    final (code, j) = await _post('/api/app/planner/approve', {'goal': goal, 'scenarioId': s.id, 'tzOffsetMin': _tz});
    approving = false;
    final ok = code == 200 && j?['ok'] == true;
    if (!ok) {
      approvalMessage = plannerError(code, j);
    } else if (j!['approved'] == true) {
      approvalMessage = 'Plan approved — Mission Control is monitoring it. ${j['note']}';
    } else {
      approvalMessage = 'Plan saved but not active yet (${j['reason']}). Approve it under Missions when the wallbox is online. ${j['note']}';
    }
    notifyListeners();
    await missionControl?.refresh();
    return ok;
  }

  void reset() {
    offline = false;
    goal = {};
    inputs = const {};
    notes = const [];
    questions = const [];
    plan = null;
    explanation = null;
    selectedId = null;
    approvalMessage = null;
    turns.clear();
    notifyListeners();
  }

  /// Copies the goal into the What-If Lab (the Lab recomputes locally with the same model).
  void openInLab(TwinLabState lab) {
    final dep = _d(goal['departureAtMs']);
    int? depMin;
    if (dep != null) {
      final t = DateTime.fromMillisecondsSinceEpoch(dep.toInt());
      depMin = t.hour * 60 + t.minute;
    }
    int? hm(Object? s) {
      if (s is! String || s.length != 5) return null;
      return int.parse(s.substring(0, 2)) * 60 + int.parse(s.substring(3));
    }

    final ws = hm(goal['windowStartLocal']);
    final we = hm(goal['windowEndLocal']);
    final userPower = _d(goal['chargingPowerKw']);
    lab.update((x) => x.copyWith(
          capacityKwh: () => inputs['batteryCapacityKwh']?.value ?? x.capacityKwh,
          startSocPct: () => _d(goal['currentSocPct']) ?? x.startSocPct,
          targetSocPct: () => selected?.targetSocPct ?? _d(goal['targetSocPct']) ?? x.targetSocPct,
          efficiencyPct: () => inputs['efficiencyPct']?.source == 'ASSUMED' ? null : (inputs['efficiencyPct']?.value ?? x.efficiencyPct),
          powerSource: userPower != null ? PowerSource.manual : x.powerSource,
          manualPowerKw: () => userPower ?? x.manualPowerKw,
          departureMin: () => depMin,
          window: () => ws != null && we != null ? TwinWindow(ws, we) : x.window,
        ));
  }
}
