import 'package:flutter/foundation.dart';

import '../ai/ai_answer.dart';
import '../ai/offline_ai.dart';
import '../ai/smartcharge_ai.dart';
import '../core/constants/brand.dart';
import '../l10n/l10n.dart';
import '../models/models.dart';
import '../state/app_settings.dart';
import '../state/charging_insights.dart';
import '../state/cost_tracker.dart';
import '../state/mission_control.dart';
import '../state/wallbox_controller.dart';
import 'insights.dart';
import 'scenario.dart';
import 'twin_engine.dart';

/// What the energy scene should show for the lab (always SIMULATED).
@immutable
class LabSceneState {
  const LabSceneState({required this.flowing, this.socFraction, this.complete = false, this.blocked = false});
  final bool flowing;
  final double? socFraction;
  final bool complete;

  /// A constraint makes the selected plan impossible (scene shows a break).
  final bool blocked;
}

enum AiStatus { idle, loading, done, unavailable, failed }

/// State of the What-If Lab. Reads the wallbox, never commands it: this class
/// has no path to WallboxController's command methods or the command API.
/// The only backend calls are the agent (explanations) and mission creation
/// (validation through the existing approval flow).
class TwinLabState extends ChangeNotifier {
  TwinLabState({required this.settings, required this.wallbox, this.cost, this.missionControl, SmartChargeAi? ai, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        ai = ai ?? SmartChargeAi(gemini: missionControl?.askGemini) {
    _inputs = _initialInputs();
    _capture();
    _evaluate();
  }

  final AppSettings settings;
  final WallboxController wallbox;
  final CostTracker? cost;
  final MissionControlState? missionControl;

  /// Gemini (backend agent) with the on-device fallback (Demo Mode).
  final SmartChargeAi ai;
  final DateTime Function() _clock;

  late ScenarioInputs _inputs;
  ScenarioInputs? _baselineInputs;
  late ScenarioContext _context;
  late ScenarioEvaluation _eval;
  ScenarioEvaluation? _baselineEval;
  TwinStrategy? _selected;

  /// The power source follows the best available evidence until the user picks one.
  bool _powerChosen = false;
  double _scrub = 0;
  DateTime? capturedAt;

  AiStatus aiStatus = AiStatus.idle;
  String? aiText;
  String? aiError;

  /// Who wrote [aiText]: Gemini or the Offline AI (badge).
  AiSource? aiSource;
  List<McToolCall> aiTools = const [];
  String? validationMessage;
  bool validating = false;

  ScenarioInputs get inputs => _inputs;
  ScenarioInputs? get baselineInputs => _baselineInputs;
  ScenarioContext get context => _context;
  ScenarioEvaluation get evaluation => _eval;
  ScenarioEvaluation? get baselineEvaluation => _baselineEval;
  bool get differsFromBaseline => _baselineInputs != null && _baselineInputs != _inputs;
  double get scrub => _scrub;

  TwinStrategy get selected {
    final cmp = _eval.comparison;
    final s = _selected ?? cmp?.recommended ?? TwinStrategy.now;
    return s;
  }

  TwinResult? get selectedResult => _eval.comparison?.of(selected);

  List<Insight> insights({required String Function(double ms) time}) => buildInsights(_eval, time: time);

  // ───────────── context ─────────────

  ScenarioInputs _initialInputs() {
    final session = wallbox.activeSession.value;
    final ctx = _readContext();
    return ScenarioInputs(
      capacityKwh: settings.vehicleCapacityKwh,
      startSocPct: session == null ? null : settings.sessionStartSoc(session.sessionId),
      efficiencyPct: settings.chargingEfficiencyPct,
      powerSource: ctx.measuredPowerW != null
          ? PowerSource.measured
          : (ctx.historyPowerW != null ? PowerSource.history : PowerSource.manual),
    );
  }

  ScenarioContext _readContext() {
    final now = _clock();
    final c = wallbox;
    final m = c.measurements.value;
    final prov = provenanceOf(c, settings.connectionMode);
    final simulated = prov == DataProvenance.simulated;
    double? measured;
    String? basis;
    if (c.isLive && c.chargingStatus == ChargingStatus.charging && (m?.power ?? 0) > 100) {
      measured = m!.power;
      basis = switch (prov) {
        DataProvenance.live => 'MEASURED_REAL',
        DataProvenance.simulated => 'MEASURED_SIMULATED',
        _ => 'MEASURED_UNVERIFIED',
      };
    }
    final past = c.sessions.where((s) => !s.isActive && s.averagePowerW > 100).take(5).toList();
    final hist = past.isEmpty ? null : past.map((s) => s.averagePowerW).reduce((a, b) => a + b) / past.length;
    final rate = cost?.snapshot.ratePerKwh;
    return ScenarioContext(
      nowMs: now.millisecondsSinceEpoch,
      tzOffsetMin: now.timeZoneOffset.inMinutes,
      measuredPowerW: measured,
      measuredBasis: basis,
      historyPowerW: hist,
      historyBasis: hist == null ? null : (simulated ? 'HISTORY_SIMULATED' : 'HISTORY'),
      voltageV: c.isLive ? m?.voltage : null,
      chargerLimitA: c.hasTelemetry ? (c.status.currentLimitA ?? HardwareSpec.defaultCurrentLimitA) : null,
      tariff: rate == null
          ? null
          : TwinTariff.flat(rate, currency: 'EGP', note: 'Marginal rate of the current monthly bracket (tiered tariff, not time-of-use).'),
    );
  }

  void _capture() {
    _context = _readContext();
    capturedAt = _clock();
  }

  void _evaluate() {
    _eval = evaluateScenario(_inputs, _context);
    _baselineEval = _baselineInputs == null ? null : evaluateScenario(_baselineInputs!, _context);
    if (_selected != null && _eval.comparison?.of(_selected!)?.applicable == false) _selected = null;
    _scrub = _scrub.clamp(0, 1);
  }

  /// Re-reads live measurements (the lab does not follow 2 Hz telemetry on its own).
  void refreshContext() {
    _capture();
    if (!_powerChosen) {
      final best = _context.measuredPowerW != null
          ? PowerSource.measured
          : (_context.historyPowerW != null ? PowerSource.history : PowerSource.manual);
      _inputs = _inputs.copyWith(powerSource: best);
    }
    _evaluate();
    notifyListeners();
  }

  // ───────────── inputs ─────────────

  void update(ScenarioInputs Function(ScenarioInputs) f) {
    final next = f(_inputs);
    if (next == _inputs) return;
    if (next.powerSource != _inputs.powerSource) _powerChosen = true;
    _inputs = next;
    _evaluate();
    validationMessage = null;
    notifyListeners();
  }

  void select(TwinStrategy s) {
    _selected = s;
    notifyListeners();
  }

  void scrubTo(double v) {
    _scrub = v.clamp(0, 1);
    notifyListeners();
  }

  void pinBaseline() {
    _baselineInputs = _inputs;
    _evaluate();
    notifyListeners();
  }

  void resetToBaseline() {
    if (_baselineInputs == null) return;
    _inputs = _baselineInputs!;
    _evaluate();
    notifyListeners();
  }

  /// Reload inputs from Settings and the current session (keeps the baseline).
  void resetToSaved() {
    _inputs = _initialInputs();
    _capture();
    _evaluate();
    notifyListeners();
  }

  // ───────────── timeline / scene ─────────────

  /// Timeline span for the selected plan: now → max(completion, deadline), ≥ 1 h.
  (double, double) get span {
    final start = _context.nowMs.toDouble();
    final r = selectedResult;
    var end = start + 3600000;
    if (r?.completionMs != null && r!.completionMs! > end) end = r.completionMs!;
    final dl = _eval.input?.deadlineMs?.toDouble();
    if (dl != null && dl > end) end = dl;
    return (start, end);
  }

  double get scrubTime {
    final (a, b) = span;
    return a + (b - a) * _scrub;
  }

  TwinState? get scrubState {
    final r = selectedResult;
    if (r == null || !r.applicable) return null;
    return stateAt(r, scrubTime);
  }

  LabSceneState get scene {
    final r = selectedResult;
    final st = scrubState;
    if (r == null || st == null || !_eval.ready) return const LabSceneState(flowing: false);
    final soc = socAfter(_inputs, st.deliveredWh) / 100;
    return LabSceneState(
      flowing: st.charging,
      socFraction: soc,
      complete: r.completionMs != null && scrubTime >= r.completionMs!,
      blocked: r.violations.isNotEmpty,
    );
  }

  // ───────────── AI + backend validation ─────────────

  bool get canUseBackend => missionControl?.paired ?? false;

  /// Summary of computed facts sent to the agent (it explains; it does not compute).
  String explanationPrompt({required String Function(double ms) time}) {
    final e = _eval;
    final s = _inputs;
    final b = StringBuffer()
      ..writeln('Explain this Digital Twin scenario. These numbers were COMPUTED by the app\'s deterministic twin (SIMULATION, '
          'not a measurement). Do not recompute or change anything and do not request any actions. Explain the trade-offs, '
          'the main uncertainty, and which input matters most, in under 120 words.')
      ..writeln('Inputs: capacity ${s.capacityKwh} kWh, start ${s.startSocPct} %, target ${s.targetSocPct} %, '
          'efficiency ${s.efficiencyPct ?? '90 (assumed)'} %, power ${(e.input!.powerW / 1000).toStringAsFixed(2)} kW (${e.powerBasis}), '
          'energy at the wall ${(e.input!.targetWh / 1000).toStringAsFixed(2)} kWh'
          '${e.input!.deadlineMs != null ? ', departure ${time(e.input!.deadlineMs!.toDouble())}' : ''}.');
    for (final r in e.comparison!.results) {
      b.writeln(r.feasible
          ? '${planName(r.strategy)}: start ${time(r.startMs!)}, done ${time(r.completionMs!)}'
              '${r.estimatedCost != null ? ', ≈${r.estimatedCost} ${r.currency}' : ''}${r.worstCaseFeasible ? '' : ', misses target at low power'}.'
          : '${planName(r.strategy)}: not possible — ${reasonText(r)}');
    }
    if (e.comparison!.notes.isNotEmpty) b.writeln(e.comparison!.notes.first);
    for (final x in e.sensitivities.take(3)) {
      b.writeln('Sensitivity: ${x.factor} ${x.change} → '
          '${x.becomesInfeasible ? 'becomes infeasible' : x.deltaMinutes == null ? 'n/a' : '${x.deltaMinutes!.round()} min'}.');
    }
    b.writeln('Tariff: ${_context.tariff == null ? 'none' : 'tiered monthly (marginal rate only), not time-of-use'}.');
    return b.toString();
  }

  String get aiLang => settings.language == AppLanguage.ar ? 'ar' : 'en';

  /// Facts the offline engine may use (tariff + month-to-date kWh).
  AiFacts get aiFacts => AiFacts(
        tariff: settings.tariff,
        monthToDateKwh: cost?.snapshot.totalKwh,
        voltageV: _context.voltageV,
        simulated: settings.connectionMode == ConnectionMode.simulator,
      );

  /// Explains the computed scenario: Gemini when available (≤ 8 s), else the
  /// Offline AI from the same computed numbers. Never a dead end.
  Future<void> explain({required String Function(double ms) time}) async {
    if (!_eval.ready || aiStatus == AiStatus.loading) return;
    aiStatus = AiStatus.loading;
    aiText = null;
    aiError = null;
    aiSource = null;
    aiTools = const [];
    notifyListeners();
    final lang = aiLang;
    final ans = await ai.explain(
      prompt: explanationPrompt(time: time),
      offlineAnswer: () => ai.offline.explainScenario(_eval, _inputs, lang: lang, time: time, facts: aiFacts),
      lang: lang,
    );
    aiStatus = AiStatus.done;
    aiText = ans.text;
    aiSource = ans.source;
    notifyListeners();
  }

  /// Mission spec for backend validation (the backend recomputes authoritatively).
  Map<String, dynamic>? missionSpec() {
    if (!_eval.ready) return null;
    final s = _inputs;
    String hhmm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
    return {
      'goal': s.departureMin != null ? 'DEPART_BY' : (s.window != null ? 'WINDOW' : 'ESTIMATE'),
      'targetSocPct': s.targetSocPct,
      'currentSocPct': s.startSocPct,
      'batteryCapacityKwh': s.capacityKwh,
      if (s.powerSource == PowerSource.manual) 'assumedPowerW': s.manualPowerKw! * 1000,
      if (s.departureMin != null) 'departureLocal': hhmm(s.departureMin!),
      if (s.window != null) 'windowStartLocal': hhmm(s.window!.startMin),
      if (s.window != null) 'windowEndLocal': hhmm(s.window!.endMin),
      'note': 'Created from the Digital Twin What-If Lab',
    };
  }

  Future<void> validateOnBackend() async {
    final mc = missionControl;
    final spec = missionSpec();
    if (mc == null || !mc.paired || spec == null) {
      validationMessage = 'Backend validation needs Internet pairing and a complete scenario.';
      notifyListeners();
      return;
    }
    validating = true;
    notifyListeners();
    final err = await mc.createMission(spec);
    validating = false;
    validationMessage = err ?? 'Sent to Mission Control: the backend re-simulated it. Review and approve it under Missions.';
    notifyListeners();
  }
}
