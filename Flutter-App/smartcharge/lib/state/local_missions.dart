// Offline missions (Demo Mode, 2026-11-18).
//
// When Mission Control's backend cannot be used (not paired / offline), a plan
// can still become a mission: it is re-simulated on the phone with the same
// Digital Twin ("validated locally"), waits for the user's approval, then runs
// on the VIRTUAL wallbox through [TwinRunController] and completes with a
// summary. It never reaches the real wallbox.

import 'package:flutter/foundation.dart';

import '../ai/ai_answer.dart';

import '../twin/twin_run.dart';

enum LocalMissionStatus { awaitingApproval, active, completed, failed, cancelled }

class LocalMission {
  LocalMission({
    required this.id,
    required this.createdAt,
    required this.plan,
    required this.title,
    this.deadline,
    this.predictedCompletion,
    this.predictedCostEgp,
  });

  final String id;
  final DateTime createdAt;
  final RunPlan plan;
  final String title;
  final DateTime? deadline;
  final DateTime? predictedCompletion;
  final double? predictedCostEgp;
  LocalMissionStatus status = LocalMissionStatus.awaitingApproval;
  String? summary;

  /// Who wrote [summary] (badge).
  AiSource summarySource = AiSource.offline;

  /// Shown on every local mission: the backend did not recompute it.
  static const validation = 'validated locally';

  bool get isOpen => status == LocalMissionStatus.awaitingApproval || status == LocalMissionStatus.active;
}

class LocalMissionStore extends ChangeNotifier {
  LocalMissionStore({required this.run, DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    run.addListener(_onRun);
  }

  final TwinRunController run;
  final DateTime Function() _clock;
  final List<LocalMission> missions = [];
  int _n = 0;
  LocalMission? _running;
  LocalMission? _last;

  LocalMission create(RunPlan plan, {required String title, DateTime? deadline, DateTime? predictedCompletion, double? predictedCostEgp}) {
    final m = LocalMission(
      id: 'LOCAL-${++_n}',
      createdAt: _clock(),
      plan: plan,
      title: title,
      deadline: deadline,
      predictedCompletion: predictedCompletion,
      predictedCostEgp: predictedCostEgp,
    );
    missions.insert(0, m);
    notifyListeners();
    return m;
  }

  /// Approval by the user → runs on the virtual wallbox. False when no virtual wallbox.
  Future<bool> approve(String id, {int speed = 600}) async {
    final m = missions.where((x) => x.id == id).firstOrNull;
    if (m == null || m.status != LocalMissionStatus.awaitingApproval) return false;
    if (!run.available) return false;
    for (final o in missions) {
      if (o.status == LocalMissionStatus.active) o.status = LocalMissionStatus.cancelled;
    }
    m.status = LocalMissionStatus.active;
    _running = m;
    _last = null;
    notifyListeners();
    final ok = await run.start(m.plan, speed: speed);
    if (!ok && m.status == LocalMissionStatus.active) {
      m.status = LocalMissionStatus.failed;
      m.summary = 'The virtual wallbox refused the start.';
      _running = null;
      notifyListeners();
    }
    return ok;
  }

  void cancel(String id) {
    final m = missions.where((x) => x.id == id).firstOrNull;
    if (m == null || !m.isOpen) return;
    if (identical(m, _running)) run.stop();
    m.status = LocalMissionStatus.cancelled;
    _running = null;
    notifyListeners();
  }

  void _onRun() {
    // The AI summary arrives a moment after the run ends.
    final l = _last;
    final se = run.summaryExplanation;
    if (l != null && se != null && l.summary != se.text) {
      l.summary = se.text;
      l.summarySource = se.source;
      notifyListeners();
    }
    final m = _running;
    if (m == null || m.status != LocalMissionStatus.active) return;
    final terminal = switch (run.phase) {
      RunPhase.finished => LocalMissionStatus.completed,
      RunPhase.stopped || RunPhase.fault => LocalMissionStatus.failed,
      _ => null,
    };
    if (terminal != null) {
      m.status = terminal;
      final f = run.facts;
      m.summary = run.summaryExplanation?.text ?? (f == null ? null : run.ai.offline.explainRun(f, run.lang));
      m.summarySource = run.summaryExplanation?.source ?? AiSource.offline;
      _running = null;
      _last = m;
      notifyListeners();
    } else if (m.summary == null && run.summaryExplanation != null) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    run.removeListener(_onRun);
    super.dispose();
  }
}
