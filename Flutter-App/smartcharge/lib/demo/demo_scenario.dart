import 'package:flutter/foundation.dart';

import '../assistant/charging_planner.dart';
import '../assistant/goal.dart';
import '../assistant/sim_bridge.dart';
import '../comparison/twin_sim_comparison.dart';
import '../edge_ai/sim_replay_data.dart';
import '../egypt/cliff.dart';
import '../models/models.dart';
import '../simulator/sim_config.dart';
import '../simulator/virtual_wallbox.dart';
import '../simulator/virtual_wallbox_service.dart';

/// Run 5 Phase C — one-tap Demo Scenario for the graduation defense.
///
/// SIMULATED ONLY: every action goes to the [VirtualWallboxControl] (commands
/// stamped origin SIM); nothing here can reach a physical wallbox (import graph
/// checked by test). Deterministic (fixed seed 7, fixed sim dates), time
/// accelerated (60×), ~3.7 min of real time, restartable. Captions are computed
/// from what the Simulator / Twin / detector actually produce.
class DemoStep {
  const DemoStep(this.id, this.title, this.seconds);
  final String id;
  final String title;

  /// Real-time length of the step.
  final int seconds;
}

class DemoScenario extends ChangeNotifier {
  DemoScenario(this.control);

  final VirtualWallboxControl control;

  static const steps = [
    DemoStep('rfid', '1 · RFID authorized → ready → charging 16 A', 25),
    DemoStep('summer', '2 · Egyptian summer evening: AC load up, voltage sags to ~205 V (charges normally)', 25),
    DemoStep('loadmgmt', '3 · House + EV over the limit → pause → resume (SIM-only)', 40),
    DemoStep('cliff', '4 · Segment cliff: this session crosses 650 kWh', 20),
    DemoStep('assistant', '5 · Assistant (manual fallback): 80 % before 7 AM → approve → virtual run', 40),
    DemoStep('creep', '6 · Overcurrent creep: detector warning vs rule', 25),
    DemoStep('outage', '7 · Power outage → restore (no automatic resume)', 25),
    DemoStep('summary', '8 · Session summary', 20),
  ];

  static int get totalSeconds => steps.fold(0, (a, s) => a + s.seconds);

  /// Fixed scenario (seed 7): Cairo, 15 Jul 2026 19:00, Egypt house model, 640 kWh already this month.
  static final baseConfig = SimConfig(
    vehicle: const SimVehicle(capacityKwh: 40, startSocPct: 20, targetSocPct: 80),
    nominalVoltageV: 220,
    houseProfile: HouseProfile.egyptModel,
    houseLimitA: 40,
    monthToDateHouseKwh: 640,
    startDate: DateTime(2026, 7, 15),
    startHour: 19,
    seed: 7,
  );

  int _index = -1;
  double _elapsedInStep = 0;
  bool _awaitingApproval = false;
  bool _approved = false;
  final List<String> captions = [];
  final Map<String, Object> facts = {};
  PlanResult? plan;

  int get index => _index;
  bool get running => _index >= 0 && _index < steps.length;
  bool get finished => _index >= steps.length;
  bool get awaitingApproval => _awaitingApproval;
  DemoStep? get current => running ? steps[_index] : null;
  String get caption => captions.isEmpty ? 'Tap START DEMO. Everything is SIMULATED — no hardware is controlled.' : captions.last;

  void start() {
    control.setExternalClock(true);
    captions.clear();
    facts.clear();
    plan = null;
    _approved = _awaitingApproval = false;
    _index = 0;
    _elapsedInStep = 0;
    _enter();
    notifyListeners();
  }

  void stop() {
    control.setExternalClock(false);
    _index = -1;
    _awaitingApproval = false;
    notifyListeners();
  }

  /// The approval button of step 5 (the plan is executed only after this).
  void approve() {
    if (!_awaitingApproval) return;
    _awaitingApproval = false;
    _approved = true;
    final p = plan!;
    final o = p.options.firstWhere((x) => x.id == p.recommendedId, orElse: () => p.primary!);
    control.runScenario(simConfigForPlan(o, p, baseConfig), speed: 60);
    _say('Approved → virtual execution in the Simulator (60×). The Twin predicted ${(o.acWh / 1000).toStringAsFixed(1)} kWh, '
        '${o.duration.inMinutes} min, ${o.costEgp.toStringAsFixed(2)} EGP.');
  }

  /// Advance the demo by [dt] of real time (the screen calls this from a timer; tests call it directly).
  void tick(Duration dt) {
    if (!running) return;
    control.advanceExternal(dt); // deterministic: the demo owns the virtual clock
    if (_awaitingApproval) return; // waits for the button
    _elapsedInStep += dt.inMilliseconds / 1000;
    _during();
    if (_elapsedInStep >= steps[_index].seconds) {
      _exit();
      _index++;
      _elapsedInStep = 0;
      if (running) _enter();
      if (finished) control.setExternalClock(false);
    }
    notifyListeners();
  }

  void _say(String s) {
    captions.add(s);
    notifyListeners();
  }

  void _enter() {
    final s = control.snapshot;
    switch (steps[_index].id) {
      case 'rfid':
        final r = control.runScenario(baseConfig, speed: 60); // virtual card → READY → START (authId bound)
        _say('Virtual RFID card accepted → READY → START. Charging at the portable charger\'s 16 A setting. '
            '${r.ok ? '' : 'START was refused: ${r.rejection?.wire}'}');
      case 'summer':
        control.setVoltageOverride(208);
        _say('15 July, Cairo evening: the Egypt house model adds AC load and the feeder sags. Box voltage ~205 V — '
            'normal for Egypt, NOT flagged by the anomaly detector (model v2 trained on Egyptian evening sag). '
            'Charging continues: the firmware only pauses below 195 V for 10 s (resume at ≥ 200 V for 30 s).');
      case 'loadmgmt':
        control.houseSpike(28, const Duration(minutes: 20));
        _say('House load +28 A: house + EV exceeds the 40 A limit → load management PAUSES charging, and resumes only after '
            '60 s below the resume threshold and 120 s since the last switch. SIM-only: the real box has no house sensor.');
      case 'cliff':
        final t = control.config.tariff;
        final sessionKwh = (control.config.targetAcWh ?? 0) / 1000;
        final c = CliffAnalysis.of(t, monthToDateKwh: control.config.monthToDateHouseKwh, sessionKwh: sessionKwh);
        facts['cliff'] = c;
        _say(c.crossesBoundary
            ? 'This ${sessionKwh.toStringAsFixed(1)} kWh session crosses ${c.boundariesCrossed.last.toStringAsFixed(0)} kWh: '
                'the bill rises by ${c.sessionCostEgp.toStringAsFixed(0)} EGP although ${sessionKwh.toStringAsFixed(1)} kWh × the '
                'current price looks like ${c.atCurrentRateEgp.toStringAsFixed(0)} EGP. Charging at most '
                '${c.kwhToNextBoundary!.toStringAsFixed(1)} kWh this month avoids the cliff. (No time-of-use pricing in Egypt.)'
            : 'This session stays inside the current segment.');
      case 'assistant':
        final ctx = planContextFor(baseConfig,
            now: DateTime(2026, 7, 15, 22), currentChargerSettingA: 16, tariff: baseConfig.tariff);
        plan = planCharging(
          GoalDraft(currentSocPct: 30, targetSocPct: 80, batteryCapacityKwh: 40, deadline: DateTime(2026, 7, 16, 7)),
          ctx,
        );
        final o = plan!.primary;
        _awaitingApproval = o != null;
        _say(o == null
            ? 'No feasible plan.'
            : 'Goal "80 % before 7 AM" (manual form — Gemini not used in the demo). Twin plan: start ${_hm(o.start)}, '
                '${(o.acWh / 1000).toStringAsFixed(1)} kWh, done ${_hm(o.completionWithPauses)}, '
                '${o.costEgp.toStringAsFixed(2)} EGP. Tap APPROVE & RUN IN SIMULATOR.');
      case 'creep':
        final r = creepFromReplay();
        facts['creep'] = r;
        _say(r.mlFirst
            ? 'Overcurrent creep (SIM replay, same stream as the ESP32): ML warning at ${r.currentAtWarnA.toStringAsFixed(1)} A, '
                'before the 21 A rule.'
            : 'Overcurrent creep (SIM replay, same stream as the ESP32): warning at ${r.currentAtWarnA.toStringAsFixed(1)} A, '
                'raised by the ${r.byRule ? 'creep rule (> 21 A)' : 'detector'} — with the Egyptian model v2 the ML no longer '
                'warns earlier than the rule (Run 4 trade-off).');
        control.triggerAbnormal(SimAbnormal.overcurrentSpike);
        _say("Abnormal 24 A draw injected in the virtual wallbox → the state machine's software overcurrent "
            'supervision trips the session (FAULT). The detector is advisory; protection stays in firmware + VA-Protector.');
      case 'outage':
        control.cutGrid();
        _say('Power outage: the session ends (GRID_LOST), contactor open.');
      case 'summary':
        final sum = control.summary();
        facts['summary'] = sum ?? 'none';
        _say(sum == null
            ? 'No session recorded.'
            : 'Summary: ${(sum.energyWh / 1000).toStringAsFixed(2)} kWh, ${sum.costEgp.toStringAsFixed(2)} EGP, '
                '${sum.events.length} events. All values SIMULATED.');
    }
    if (s.state == ChargingStatus.fault) control.clearInjectedFaults();
  }

  void _during() {
    if (steps[_index].id == 'outage' && _elapsedInStep >= 10 && !control.snapshot.gridAvailable) {
      control.restoreGrid();
      _say('Power restored: wallbox IDLE — charging does NOT resume automatically (current firmware policy).');
    }
  }

  void _exit() {
    switch (steps[_index].id) {
      case 'summer':
        control.setVoltageOverride(null);
      case 'assistant':
        if (_approved) {
          final sum = control.summary();
          if (sum != null) {
            final cmp = compareTwinAndSim(sum);
            facts['comparison'] = cmp;
            _say('Twin vs Simulator: ${cmp.explanations.isEmpty ? 'agreement within tolerance' : cmp.explanations.first.text}');
          }
        }
      default:
    }
  }

  static String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// Creep clip of the SIM replay stream: where the warning (5 consecutive
  /// anomalous frames) fires and whether a rule or the ML alone raised it.
  static CreepResult creepFromReplay() {
    const creepLabel = 3, creepRule = 1 << 5, absOc = 1 << 4;
    var run = 0, mlRun = 0;
    for (var k = 0; k < simReplayLabel.length; k++) {
      if (simReplayLabel[k] != creepLabel) {
        run = mlRun = 0;
        continue;
      }
      final anom = simReplayAnomalous[k] == 1;
      final rule = simReplayFlags[k] & (creepRule | absOc) != 0;
      run = anom ? run + 1 : 0;
      mlRun = (anom && simReplayFlags[k] == 0) ? mlRun + 1 : 0;
      if (run == simReplayNConsec) {
        return CreepResult(currentAtWarnA: simReplayIevCenti[k] / 100, byRule: rule, mlFirst: mlRun >= simReplayNConsec);
      }
    }
    return const CreepResult(currentAtWarnA: double.nan, byRule: false, mlFirst: false);
  }
}

@immutable
class CreepResult {
  const CreepResult({required this.currentAtWarnA, required this.byRule, required this.mlFirst});
  final double currentAtWarnA;
  final bool byRule;
  final bool mlFirst;
}
