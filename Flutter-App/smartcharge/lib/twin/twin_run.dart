// Digital Twin live run (Demo Mode, 2026-11-18).
//
// "Run in Simulation": plays a Twin plan on the existing VirtualWallbox —
// virtual RFID authorization, contactor ON (virtual), live V/A/kW, energy and
// ≈ cost accumulating, SoC rising from the USER-ENTERED start (estimated),
// time acceleration 1× / 10× / 60× / 600×, event injection (grid sag, outage,
// overcurrent creep, sensor disconnected, welded contactor) and a summary.
//
// Isolation: this class only receives a [VirtualWallboxControl] (origin SIM).
// It never sees the WallboxController, a physical service or the command API.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ai/ai_answer.dart';
import '../ai/offline_ai.dart';
import '../ai/smartcharge_ai.dart';
import '../edge_ai/anomaly_status.dart';
import '../models/models.dart';
import '../models/tariff.dart';
import '../simulator/sim_config.dart';
import '../simulator/virtual_wallbox.dart';
import '../simulator/virtual_wallbox_service.dart';

/// What a live run follows (all user-entered; the box cannot read the car).
@immutable
class RunPlan {
  const RunPlan({
    required this.capacityKwh,
    required this.startSocPct,
    required this.targetSocPct,
    this.chargerSettingA = 16,
    this.start,
    this.monthToDateKwh = 180,
    this.tariff = ElectricityTariff.egyptCurrentApprox,
    this.label = 'Twin plan',
  });

  final double capacityKwh;
  final double startSocPct;
  final double targetSocPct;
  final double chargerSettingA;

  /// Simulated start time (null = now).
  final DateTime? start;
  final double monthToDateKwh;
  final ElectricityTariff tariff;
  final String label;

  RunPlan copyWith({double? chargerSettingA, DateTime? start, double? startSocPct, double? targetSocPct, double? capacityKwh}) => RunPlan(
        capacityKwh: capacityKwh ?? this.capacityKwh,
        startSocPct: startSocPct ?? this.startSocPct,
        targetSocPct: targetSocPct ?? this.targetSocPct,
        chargerSettingA: chargerSettingA ?? this.chargerSettingA,
        start: start ?? this.start,
        monthToDateKwh: monthToDateKwh,
        tariff: tariff,
        label: label,
      );

  SimConfig toConfig(DateTime now) {
    final t = start ?? now;
    return SimConfig(
      vehicle: SimVehicle(capacityKwh: capacityKwh, startSocPct: startSocPct, targetSocPct: targetSocPct),
      chargerSettingA: chargerSettingA,
      monthToDateHouseKwh: monthToDateKwh,
      tariff: tariff,
      startDate: DateTime(t.year, t.month, t.day),
      startHour: t.hour,
      startMinute: t.minute,
    );
  }
}

enum RunPhase { idle, authorizing, charging, paused, fault, gridLost, finished, stopped }

/// Events the presenter can inject during a live run.
enum RunEvent {
  gridSag('Grid sag (≈ 192 V)', 'هبوط جهد الشبكة (≈ 192 فولت)'),
  restoreVoltage('Voltage back to normal', 'رجوع الجهد للطبيعي'),
  outage('Power outage', 'انقطاع الكهرباء'),
  restoreGrid('Power restored', 'رجوع الكهرباء'),
  overcurrentCreep('Overcurrent creep (24 A)', 'زحف التيار (24 أمبير)'),
  sensorDisconnected('Voltage sensor disconnected', 'فصل حساس الجهد'),
  weldedContactor('Welded contactor', 'كونتاكتور ملحوم');

  const RunEvent(this.en, this.ar);
  final String en;
  final String ar;

  /// The class the Edge-AI detector reports for this event (SIM stream).
  AnomalyClass get anomaly => switch (this) {
        RunEvent.gridSag => AnomalyClass.voltageSagUnderLoad,
        RunEvent.outage => AnomalyClass.dropoutStale,
        RunEvent.overcurrentCreep => AnomalyClass.overcurrentCreep,
        RunEvent.sensorDisconnected => AnomalyClass.implausibleValues,
        RunEvent.weldedContactor => AnomalyClass.currentWhileOff,
        RunEvent.restoreVoltage || RunEvent.restoreGrid => AnomalyClass.normal,
      };
}

/// One line of the live timeline.
@immutable
class RunLogEntry {
  const RunLogEntry(this.simTime, this.text, {this.critical = false});
  final DateTime simTime;
  final String text;
  final bool critical;
}

class TwinRunController extends ChangeNotifier {
  TwinRunController({
    required this.control,
    SmartChargeAi? ai,
    DateTime Function()? clock,
    this.authorizeDelay = const Duration(milliseconds: 1400),
  })  : ai = ai ?? SmartChargeAi(),
        _clock = clock ?? DateTime.now;

  /// The virtual wallbox, or null when the app is not in Simulation mode.
  final VirtualWallboxControl? Function() control;
  final SmartChargeAi ai;
  final DateTime Function() _clock;

  /// How long the "virtual RFID card" step is shown before the session starts.
  final Duration authorizeDelay;

  static const speeds = [1, 10, 60, 600];

  RunPlan? plan;

  /// A plan handed over by the Lab / Planner / tour, shown in the Live view's
  /// editable chips before the user presses Run.
  RunPlan? draft;
  int draftVersion = 0;
  RunPhase phase = RunPhase.idle;
  int speed = 600;
  final List<RunLogEntry> log = [];

  /// Edge-AI view of the run (SIM stream; advisory).
  AnomalyClass anomaly = AnomalyClass.normal;
  RunEvent? lastEvent;
  AiAnswer? eventExplanation;
  AiAnswer? summaryExplanation;
  bool explaining = false;
  String lang = 'en';

  VirtualWallboxControl? _bound;
  int _seenEvents = 0;
  int _pauses = 0;
  bool _sag = false;

  bool get available => control() != null;
  bool get active => phase != RunPhase.idle && phase != RunPhase.finished && phase != RunPhase.stopped;
  SimSnapshot? get snapshot => _bound?.snapshot;
  bool get voltageSag => _sag;
  int get pauses => _pauses;

  /// Estimated battery % (from the USER-ENTERED start, not measured).
  double? get socEstimatePct {
    final p = plan;
    final s = _bound?.summary();
    if (p == null) return null;
    final wh = s?.energyWh ?? 0;
    final eff = _bound?.config.assumptions.chargerEfficiency ?? 0.9;
    final v = p.startSocPct + wh / 1000 * eff / p.capacityKwh * 100;
    return v.clamp(0, 100).toDouble();
  }

  double get progress {
    final p = plan;
    final soc = socEstimatePct;
    if (p == null || soc == null || p.targetSocPct <= p.startSocPct) return 0;
    return ((soc - p.startSocPct) / (p.targetSocPct - p.startSocPct)).clamp(0, 1).toDouble();
  }

  /// Remaining simulated time at the current power, or null.
  Duration? get remaining {
    final p = plan;
    final snap = snapshot;
    final soc = socEstimatePct;
    if (p == null || snap == null || soc == null) return null;
    final w = snap.measurements.power ?? 0;
    if (w < 100) return null;
    final eff = _bound?.config.assumptions.chargerEfficiency ?? 0.9;
    final wh = (p.targetSocPct - soc).clamp(0, 100) / 100 * p.capacityKwh * 1000 / eff;
    return Duration(seconds: (wh / w * 3600).round());
  }

  // ───────────────────────── run ─────────────────────────

  /// Starts a live run of [p]. Returns false when no virtual wallbox exists.
  Future<bool> start(RunPlan p, {int? speed}) async {
    final c = control();
    if (c == null) return false;
    _bind(c);
    plan = p;
    if (speed != null && speeds.contains(speed)) this.speed = speed;
    log.clear();
    anomaly = AnomalyClass.normal;
    lastEvent = null;
    eventExplanation = null;
    summaryExplanation = null;
    _pauses = 0;
    _sag = false;
    c.reset();
    _seenEvents = c.simEvents.length;
    phase = RunPhase.authorizing;
    _note(lang == 'ar' ? 'كارت RFID افتراضي (SIM:01) — تفويض محاكاة' : 'Virtual RFID card (SIM:01) — SIMULATED authorization');
    notifyListeners();
    await Future<void>.delayed(authorizeDelay);
    if (phase != RunPhase.authorizing || plan != p) return false; // stopped meanwhile
    final r = c.runScenario(p.toConfig(_clock()), speed: this.speed);
    _seenEvents = 0;
    if (!r.ok) {
      phase = RunPhase.stopped;
      _note('START rejected: ${r.rejection?.name ?? 'unknown'}', critical: true);
      notifyListeners();
      return false;
    }
    phase = RunPhase.charging;
    _note(lang == 'ar' ? 'الكونتاكتور ON (افتراضي) — بدأ الشحن' : 'Contactor ON (virtual) — charging started');
    _sync();
    return true;
  }

  void prepare(RunPlan p) {
    draft = p;
    draftVersion++;
    notifyListeners();
  }

  void setSpeed(int s) {
    if (!speeds.contains(s)) return;
    speed = s;
    _bound?.setSpeed(s);
    notifyListeners();
  }

  /// Stops the virtual session (SIM command).
  Future<void> stop() async {
    final c = _bound;
    if (phase == RunPhase.authorizing) {
      phase = RunPhase.stopped;
      notifyListeners();
      return;
    }
    if (c == null || !active) return;
    await c.command(WallboxCommand.stopCharging);
    _sync();
    if (active) {
      phase = RunPhase.stopped;
      notifyListeners();
    }
  }

  void inject(RunEvent e) {
    final c = _bound;
    if (c == null) return;
    lastEvent = e;
    switch (e) {
      case RunEvent.gridSag:
        _sag = true;
        c.setVoltageOverride(192); // below the 195 V pause threshold, above the 190 V VA-Protector trip
      case RunEvent.restoreVoltage:
        _sag = false;
        c.setVoltageOverride(null);
      case RunEvent.outage:
        c.cutGrid();
      case RunEvent.restoreGrid:
        c.restoreGrid();
      case RunEvent.overcurrentCreep:
        c.triggerAbnormal(SimAbnormal.overcurrentSpike);
      case RunEvent.sensorDisconnected:
        c.triggerAbnormal(SimAbnormal.voltageSensorDisconnected);
      case RunEvent.weldedContactor:
        c.triggerAbnormal(SimAbnormal.weldedContactor);
        // Welding is only visible once the contactor is commanded OPEN.
        unawaited(c.command(WallboxCommand.stopCharging));
    }
    anomaly = e.anomaly;
    _note('${lang == 'ar' ? 'حدث محاكاة' : 'Injected (SIM)'}: ${lang == 'ar' ? e.ar : e.en}', critical: e.anomaly != AnomalyClass.normal);
    _sync();
    if (e.anomaly != AnomalyClass.normal) unawaited(explainEvent());
  }

  /// AI explanation of the current event / fault (Gemini → Offline AI).
  Future<void> explainEvent() async {
    final snap = snapshot;
    final faults = snap?.faults.toList() ?? const <FaultCode>[];
    explaining = true;
    notifyListeners();
    final a = anomaly;
    final prompt = 'Explain to the wallbox owner, in under 80 words, this SIMULATED event on the SmartCharge wallbox: '
        'Edge-AI class "${a.label}", active faults ${faults.map((f) => f.wire).join(', ').ifEmpty('none')}, '
        'voltage ${snap?.measurements.voltage?.toStringAsFixed(0) ?? '?'} V, current ${snap?.measurements.current?.toStringAsFixed(1) ?? '?'} A. '
        'Say what the firmware safety logic does. Do not request any actions.';
    eventExplanation = await ai.explain(
      prompt: prompt,
      lang: lang,
      offlineAnswer: () => [
        ai.offline.explainAnomaly(a, lang: lang),
        for (final f in faults) ai.offline.explainFault(f, lang),
      ].join('\n\n'),
    );
    explaining = false;
    notifyListeners();
  }

  RunFacts? get facts {
    final s = _bound?.summary();
    final p = plan;
    if (s == null || p == null) return null;
    return RunFacts(
      energyKwh: s.energyWh / 1000,
      duration: s.elapsed,
      costEgp: s.costEgp,
      startSocPct: p.startSocPct,
      endSocPct: socEstimatePct,
      targetSocPct: p.targetSocPct,
      faults: snapshot?.faults.toList() ?? const [],
      pauses: s.pauseCount.values.fold(0, (a, b) => a + b),
      completed: s.finalStatus == SessionFinalStatus.completed,
      monthToDateKwh: s.monthToDateKwhAtStart,
    );
  }

  Future<void> _explainSummary() async {
    final f = facts;
    if (f == null) return;
    summaryExplanation = await ai.explain(
      prompt: 'Summarise this SIMULATED charging session for the owner in under 70 words: ${f.energyKwh.toStringAsFixed(2)} kWh, '
          '${f.duration.inMinutes} min, ≈ ${f.costEgp.toStringAsFixed(1)} EGP, estimated battery ${f.startSocPct?.round()} % → ${f.endSocPct?.round()} % '
          '(from the user-entered start), pauses ${f.pauses}, faults ${f.faults.map((x) => x.wire).join(', ').ifEmpty('none')}. '
          'Do not request any actions.',
      lang: lang,
      offlineAnswer: () => ai.offline.explainRun(f, lang),
    );
    notifyListeners();
  }

  void reset() {
    plan = null;
    phase = RunPhase.idle;
    log.clear();
    anomaly = AnomalyClass.normal;
    lastEvent = null;
    eventExplanation = null;
    summaryExplanation = null;
    notifyListeners();
  }

  // ───────────────────────── binding ─────────────────────────

  void _bind(VirtualWallboxControl c) {
    if (identical(c, _bound)) return;
    _bound?.removeListener(_sync);
    _bound = c;
    c.addListener(_sync);
  }

  void _note(String t, {bool critical = false}) {
    final when = _bound?.snapshot.simTime ?? _clock();
    log.insert(0, RunLogEntry(when, t, critical: critical));
    if (log.length > 40) log.removeLast();
  }

  void _sync() {
    final c = _bound;
    if (c == null || plan == null || phase == RunPhase.authorizing || phase == RunPhase.idle) return;
    final snap = c.snapshot;
    // New engine events → timeline.
    final evs = c.simEvents;
    if (_seenEvents > evs.length) _seenEvents = 0;
    for (final e in evs.skip(_seenEvents)) {
      _note(e.message, critical: e.kind.name.contains('fault'));
      if (e.kind.name.startsWith('pausedBy')) _pauses++;
    }
    _seenEvents = evs.length;

    final before = phase;
    final sum = c.summary();
    final ended = sum?.finalStatus != null && snap.state != ChargingStatus.charging && snap.state != ChargingStatus.paused;
    if (snap.faults.isNotEmpty || snap.state == ChargingStatus.fault) {
      // A fault wins over everything (e.g. welded contacts found after STOP).
      phase = RunPhase.fault;
      if (anomaly == AnomalyClass.normal && lastEvent != null) anomaly = lastEvent!.anomaly;
    } else if (phase == RunPhase.stopped || phase == RunPhase.finished || phase == RunPhase.fault) {
      // terminal
    } else if (!snap.gridAvailable) {
      phase = RunPhase.gridLost;
    } else if (ended) {
      phase = sum!.finalStatus == SessionFinalStatus.completed || sum.finalStatus == SessionFinalStatus.autoStopped
          ? RunPhase.finished
          : RunPhase.stopped;
    } else if (snap.state == ChargingStatus.paused) {
      phase = RunPhase.paused;
    } else if (snap.state == ChargingStatus.charging) {
      phase = RunPhase.charging;
    }
    if (before != phase && (phase == RunPhase.finished || phase == RunPhase.stopped || phase == RunPhase.fault)) {
      if (phase == RunPhase.fault) _note(lang == 'ar' ? 'إيقاف أمان — الكونتاكتور مفتوح' : 'Safety stop — contactor open', critical: true);
      unawaited(_explainSummary());
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _bound?.removeListener(_sync);
    super.dispose();
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
