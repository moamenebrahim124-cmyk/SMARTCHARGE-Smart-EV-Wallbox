// Digital Twin live run (Demo Mode): plan → virtual RFID → charging on the
// VirtualWallbox → finish/summary; event injection; time acceleration.

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/ai/ai_answer.dart';
import 'package:smartcharge/edge_ai/anomaly_status.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/twin/twin_run.dart';

const _plan = RunPlan(capacityKwh: 40, startSocPct: 50, targetSocPct: 80, chargerSettingA: 16);

Future<(TwinRunController, VirtualWallboxService)> _run({RunPlan plan = _plan, int speed = 600}) async {
  final svc = VirtualWallboxService(day: DateTime(2026, 11, 18));
  await svc.connect();
  svc.setExternalClock(true); // the test drives the clock
  final run = TwinRunController(control: () => svc, authorizeDelay: Duration.zero, clock: () => DateTime(2026, 11, 18, 21));
  final ok = await run.start(plan, speed: speed);
  expect(ok, isTrue);
  return (run, svc);
}

void _advance(VirtualWallboxService svc, Duration real, {Duration step = const Duration(milliseconds: 250)}) {
  var left = real;
  while (left > Duration.zero) {
    svc.advanceForTest(step);
    left -= step;
  }
}

/// Waits (real async) until [cond] holds — AI answers arrive asynchronously.
Future<void> _until(bool Function() cond, {Duration max = const Duration(seconds: 3)}) async {
  final end = DateTime.now().add(max);
  while (!cond() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('600× is an allowed time acceleration', () {
    expect(VirtualWallbox.speeds, contains(600));
    expect(TwinRunController.speeds, [1, 10, 60, 600]);
  });

  test('run: virtual RFID → charging → SoC rises from the user-entered start → finished with summary', () async {
    final (run, svc) = await _run();
    expect(run.phase, RunPhase.charging);
    expect(run.log.any((e) => e.text.contains('Virtual RFID card')), isTrue);
    expect(run.snapshot!.contactorClosed, isTrue);
    _advance(svc, const Duration(seconds: 5)); // 50 sim min at 600×
    expect(run.socEstimatePct!, greaterThan(50));
    expect(run.socEstimatePct!, lessThan(80));
    expect(run.snapshot!.sessionEnergyWh!, greaterThan(0));
    // 40 kWh × 30 % / 0.9 ≈ 13.3 kWh at ≈ 3.6 kW ≈ 3.7 h → ≈ 22 s real at 600×.
    _advance(svc, const Duration(seconds: 40));
    expect(run.phase, RunPhase.finished);
    expect(run.socEstimatePct!, closeTo(80, 1.5));
    final f = run.facts!;
    expect(f.energyKwh, closeTo(13.3, 0.6));
    expect(f.costEgp, greaterThan(0));
    await _until(() => run.summaryExplanation != null);
    expect(run.summaryExplanation, isNotNull);
    expect(run.summaryExplanation!.source, AiSource.offline, reason: 'no Gemini wired → Offline AI badge');
    expect(run.summaryExplanation!.text, contains('kWh'));
    await svc.dispose();
  }, timeout: const Timeout(Duration(minutes: 3))); // ~110 k physics steps; slow when the whole suite runs in parallel

  test('time acceleration speeds the simulated clock consistently', () async {
    final (run, svc) = await _run(speed: 60);
    final t0 = run.snapshot!.simTime;
    _advance(svc, const Duration(seconds: 10));
    expect(run.snapshot!.simTime.difference(t0).inMinutes, closeTo(10, 1));
    run.setSpeed(600);
    final t1 = run.snapshot!.simTime;
    _advance(svc, const Duration(seconds: 1));
    expect(run.snapshot!.simTime.difference(t1).inMinutes, closeTo(10, 1));
    await svc.dispose();
  });

  test('injected events: sag → Edge-AI sag class + pause; outage → grid lost; restore → resumes', () async {
    final (run, svc) = await _run(speed: 60);
    _advance(svc, const Duration(seconds: 2));
    run.inject(RunEvent.gridSag);
    expect(run.anomaly, AnomalyClass.voltageSagUnderLoad);
    _advance(svc, const Duration(seconds: 5));
    expect(run.phase, RunPhase.paused, reason: '< 195 V for 10 s pauses charging');
    await _until(() => run.eventExplanation != null && !run.explaining);
    expect(run.eventExplanation, isNotNull);
    expect(run.eventExplanation!.source, AiSource.offline);
    run.inject(RunEvent.restoreVoltage);
    run.inject(RunEvent.outage);
    _advance(svc, const Duration(seconds: 1));
    expect(run.phase, RunPhase.gridLost);
    run.inject(RunEvent.restoreGrid);
    _advance(svc, const Duration(seconds: 120));
    expect(run.phase, isNot(RunPhase.gridLost));
    await svc.dispose();
  });

  test('welded contactor → fault, safety stop, explanation names the fault', () async {
    final (run, svc) = await _run(speed: 10);
    _advance(svc, const Duration(seconds: 2));
    run.inject(RunEvent.weldedContactor);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _advance(svc, const Duration(seconds: 3));
    expect(run.phase, RunPhase.fault);
    expect(run.snapshot!.faults, contains(FaultCode.contactorWelded));
    await run.explainEvent();
    expect(run.eventExplanation!.text, contains('Welded contactor'));
    await svc.dispose();
  });

  test('sensor disconnected and overcurrent creep stop the run safely', () async {
    for (final e in [RunEvent.sensorDisconnected, RunEvent.overcurrentCreep]) {
      final (run, svc) = await _run(speed: 10);
      _advance(svc, const Duration(seconds: 1));
      run.inject(e);
      _advance(svc, const Duration(seconds: 2));
      expect(run.phase, RunPhase.fault, reason: e.name);
      expect(run.snapshot!.contactorClosed, isFalse, reason: e.name);
      await svc.dispose();
    }
  });

  test('stop ends the virtual session; no virtual wallbox → run refused', () async {
    final (run, svc) = await _run(speed: 10);
    await run.stop();
    expect(run.phase, RunPhase.stopped);
    await svc.dispose();
    final none = TwinRunController(control: () => null, authorizeDelay: Duration.zero);
    expect(await none.start(_plan), isFalse);
    expect(none.phase, RunPhase.idle);
  });
}
