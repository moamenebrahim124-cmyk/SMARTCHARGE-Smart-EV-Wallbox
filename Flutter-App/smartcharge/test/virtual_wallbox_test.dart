import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/domain/charging_math.dart';
import 'package:smartcharge/domain/load_manager.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/sim_event.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

CommandRequest sim(WallboxCommand c, {String? authId}) => CommandRequest(c, origin: DataSource.sim, authId: authId);

VirtualWallbox charging([SimConfig config = const SimConfig(houseProfile: HouseProfile.quiet)]) {
  final w = VirtualWallbox(config: config);
  expect(w.quickStart().ok, isTrue);
  return w;
}

void main() {
  group('state transitions', () {
    test('boots IDLE with load management OK and the contactor open', () {
      final w = VirtualWallbox();
      expect(w.state, ChargingStatus.idle);
      expect(w.lmState, LmState.ok);
      expect(w.contactorClosed, isFalse);
      expect(w.snapshot.requestedOn, isNull);
    });

    test('card flow: AUTH_REQUIRED → AUTHENTICATING → READY → CHARGING; START is bound to the authId', () {
      final w = VirtualWallbox();
      expect(w.handle(sim(WallboxCommand.requestAuthorization)).ok, isTrue);
      expect(w.state, ChargingStatus.authenticationRequired);
      w.presentCard(valid: true);
      expect(w.state, ChargingStatus.authenticating);
      w.advance(const Duration(milliseconds: 1400));
      expect(w.state, ChargingStatus.ready);
      final id = w.authId!;
      expect(w.handle(sim(WallboxCommand.startCharging, authId: 'stale')).rejection, CommandRejection.staleAuthorization);
      expect(w.handle(sim(WallboxCommand.startCharging, authId: id)).ok, isTrue);
      expect(w.state, ChargingStatus.charging);
      expect(w.contactorClosed, isTrue);
      expect(w.authId, isNull, reason: 'single use');
    });

    test('unknown card is denied; authorization expires after 90 s (real time)', () {
      final w = VirtualWallbox();
      w.handle(sim(WallboxCommand.requestAuthorization));
      w.presentCard(valid: false);
      w.advance(const Duration(milliseconds: 1400));
      expect(w.state, ChargingStatus.authenticationRequired);
      w.advance(const Duration(seconds: 91));
      expect(w.state, ChargingStatus.idle);
    });

    test('invalid transitions are rejected and logged', () {
      final w = VirtualWallbox();
      expect(w.handle(sim(WallboxCommand.startCharging)).rejection, CommandRejection.notAuthorized);
      expect(w.handle(sim(WallboxCommand.pauseCharging)).rejection, CommandRejection.invalidState);
      expect(w.handle(sim(WallboxCommand.resumeCharging)).rejection, CommandRejection.invalidState);
      expect(w.handle(sim(WallboxCommand.stopCharging)).rejection, CommandRejection.invalidState);
      w.quickStart();
      expect(w.handle(sim(WallboxCommand.resumeCharging)).rejection, CommandRejection.invalidState);
      expect(w.handle(sim(WallboxCommand.requestAuthorization)).rejection, CommandRejection.invalidState);
      expect(w.events.where((e) => e.kind == SimEventKind.commandRejected).length, 6);
      expect(w.state, ChargingStatus.charging, reason: 'rejections never change the state');
    });

    test('the virtual wallbox refuses REAL-origin commands', () {
      final w = VirtualWallbox();
      final r = w.handle(const CommandRequest(WallboxCommand.requestAuthorization, origin: DataSource.real));
      expect(r.rejection, CommandRejection.unsupported);
      expect(w.state, ChargingStatus.idle);
    });

    test('blocking fault trips the session to FAULT; clearing returns to IDLE', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 1));
      w.triggerAbnormal(SimAbnormal.contactorFault);
      w.advanceSim(const Duration(seconds: 1));
      expect(w.state, ChargingStatus.fault);
      expect(w.contactorClosed, isFalse);
      expect(w.summary()!.finalStatus, SessionFinalStatus.fault);
      w.clearInjectedFaults();
      w.advanceSim(const Duration(seconds: 1));
      expect(w.state, ChargingStatus.idle);
    });

    test('overcurrent spike above the 20 A limit trips after > 2 s (software cutoff)', () {
      final w = charging();
      w.advanceSim(const Duration(seconds: 30));
      w.triggerAbnormal(SimAbnormal.overcurrentSpike);
      w.advanceSim(const Duration(seconds: 8));
      expect(w.state, ChargingStatus.fault);
      expect(w.snapshot.faults, contains(FaultCode.overcurrent));
    });

    test('grid loss ends the session (GRID_OFF), no automatic resume', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 2));
      w.cutGrid();
      expect(w.state, ChargingStatus.gridOff);
      w.restoreGrid();
      w.advanceSim(const Duration(seconds: 5));
      expect(w.state, ChargingStatus.idle);
      expect(w.contactorClosed, isFalse);
    });
  });

  group('telemetry consistency', () {
    test('P = V · I · PF on every reading, with and without noise', () {
      for (final noise in [0.0, 3.0]) {
        final w = charging(SimConfig(houseProfile: HouseProfile.quiet, noisePct: noise));
        for (var k = 0; k < 40; k++) {
          w.advanceSim(const Duration(seconds: 7));
          final m = w.measurements;
          expect(m.power, closeTo(m.voltage! * m.current! * 0.98, 1e-6));
          expect(m.powerFactor, 0.98);
        }
      }
    });

    test('16 A at ≈230 V gives ≈3.6 kW and ≈3.6 kWh per hour (energy integration)', () {
      final w = charging();
      w.advanceSim(const Duration(hours: 1));
      final s = w.summary()!;
      expect(s.averageCurrent, closeTo(16, 0.05));
      expect(s.averagePowerW, closeTo(ChargingMath.activePowerW(s.averageVoltage!, 16, 0.98), 15));
      // Integral of the measured power == average power × time drawing current.
      expect(s.energyWh, closeTo(ChargingMath.energyWh(s.averagePowerW!, s.energized), s.energyWh * 0.001));
      expect(s.energyWh / 1000, closeTo(3.58, 0.05));
    });

    test('time acceleration: 10 s real at 60× equals 600 s real at 1× (deterministic)', () {
      final a = charging(), b = charging();
      b.setSpeed(60);
      for (var k = 0; k < 2400; k++) {
        a.advance(const Duration(milliseconds: 250));
      }
      for (var k = 0; k < 40; k++) {
        b.advance(const Duration(milliseconds: 250));
      }
      expect(a.simElapsed, const Duration(minutes: 10));
      expect(b.simElapsed, const Duration(minutes: 10));
      expect(b.summary()!.energyWh, closeTo(a.summary()!.energyWh, 1e-9));
      expect(b.simNow, a.simNow);
    });

    test('10× speed advances sim time 10× faster than real time', () {
      final w = VirtualWallbox()..setSpeed(10);
      w.advance(const Duration(seconds: 3));
      expect(w.simElapsed, const Duration(seconds: 30));
    });

    test('house current and month-to-date kWh accumulate; session cost follows the tariff rule', () {
      final w = charging(const SimConfig(houseProfile: HouseProfile.quiet, monthToDateHouseKwh: 190));
      w.advanceSim(const Duration(hours: 3));
      final snap = w.snapshot;
      expect(snap.houseA, closeTo(3, 0.6));
      expect(snap.houseTotalA, closeTo(19, 0.8));
      expect(snap.monthToDateKwh, greaterThan(190 + snap.sessionEnergyWh! / 1000));
      final s = w.summary()!;
      expect(s.costEgp, closeTo(s.tariff.sessionCost(monthToDateKwh: 190, sessionKwh: s.energyWh / 1000), 1e-9));
    });
  });

  group('start / pause / stop / reset', () {
    test('pause opens the contactor and freezes energy; resume continues the same session', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 5));
      expect(w.handle(sim(WallboxCommand.pauseCharging)).ok, isTrue);
      expect(w.snapshot.requestedOn, isFalse);
      w.advanceSim(const Duration(seconds: 1));
      final e = w.summary()!.energyWh;
      expect(w.measurements.current, 0);
      w.advanceSim(const Duration(minutes: 5));
      expect(w.summary()!.energyWh, e);
      expect(w.summary()!.paused[PauseCause.user], greaterThanOrEqualTo(const Duration(minutes: 5)));
      expect(w.handle(sim(WallboxCommand.resumeCharging)).ok, isTrue);
      w.advanceSim(const Duration(minutes: 1));
      expect(w.summary()!.energyWh, greaterThan(e));
      expect(w.summary()!.sessionId, 'SIM-001');
    });

    test('stop ends the session (COMPLETED) and stores it in the history', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 3));
      expect(w.handle(sim(WallboxCommand.stopCharging)).ok, isTrue);
      expect(w.state, ChargingStatus.completed);
      expect(w.history.single.finalStatus, SessionFinalStatus.stoppedByUser);
      expect(w.contactorClosed, isFalse);
    });

    test('vehicle target reached → no current → COMPLETED after 20 s (firmware rule)', () {
      final w = charging(const SimConfig(houseProfile: HouseProfile.quiet, targetEnergyWh: 1000));
      w.advanceSim(const Duration(minutes: 30));
      expect(w.state, ChargingStatus.completed);
      final s = w.summary()!;
      expect(s.finalStatus, SessionFinalStatus.completed);
      expect(s.targetReachedAfter, isNotNull);
      expect(s.energyWh, closeTo(1000, 2));
    });

    test('reset returns to the start of the run', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 10));
      w.setSpeed(60);
      w.reset();
      expect(w.state, ChargingStatus.idle);
      expect(w.simElapsed, Duration.zero);
      expect(w.summary(), isNull);
      expect(w.history, isEmpty);
      expect(w.speed, 60, reason: 'speed is a viewer preference, kept across reset');
    });
  });

  group('load management (pause/resume with hysteresis)', () {
    test('house + EV over the limit pauses within 5 windows; resume needs 60 s low and 120 s since the switch', () {
      final w = charging(); // quiet house ≈3 A, limit 40 A, EV 16 A
      w.advanceSim(const Duration(minutes: 1));
      w.houseSpike(28, const Duration(seconds: 10)); // 3 + 28 + 16 = 47 A > 40 A
      w.advanceSim(const Duration(seconds: 2));
      expect(w.state, ChargingStatus.paused);
      expect(w.lmState, LmState.paused);
      expect(w.contactorClosed, isFalse);
      // Spike over at +10 s; house 3 A < 40 − 16 − 4 = 20 A must hold for 60 s.
      w.advanceSim(const Duration(seconds: 60)); // t = +62 s
      expect(w.lmState, LmState.paused, reason: 'hold not yet complete');
      w.advanceSim(const Duration(seconds: 15)); // t = +77 s: LM OK …
      expect(w.lmState, LmState.ok);
      expect(w.state, ChargingStatus.paused, reason: '… but < 120 s since the relay switched');
      w.advanceSim(const Duration(seconds: 50)); // t = +127 s
      expect(w.state, ChargingStatus.charging);
      final s = w.summary()!;
      expect(s.pauseCount[PauseCause.loadManager], 1);
      expect(s.paused[PauseCause.loadManager]!.inSeconds, inInclusiveRange(118, 122));
    });

    test('a reading back above the resume threshold restarts the hold', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 1));
      w.houseSpike(28, const Duration(seconds: 5));
      w.advanceSim(const Duration(seconds: 40)); // low for 35 s
      w.houseSpike(20, const Duration(seconds: 5)); // 23 A > 20 A threshold
      w.advanceSim(const Duration(seconds: 50)); // low again for 45 s only
      expect(w.lmState, LmState.paused);
      w.advanceSim(const Duration(seconds: 20));
      expect(w.lmState, LmState.ok);
    });

    test('START is refused while the house load is too high', () {
      final w = VirtualWallbox(config: const SimConfig(houseProfile: HouseProfile.quiet));
      w.houseSpike(45, const Duration(minutes: 5));
      w.advanceSim(const Duration(seconds: 3));
      expect(w.lmState, LmState.paused);
      expect(w.quickStart().rejection, CommandRejection.houseLoadHigh);
    });
  });

  group('connection loss and stale data labelling', () {
    test('link loss → OFFLINE label, remote START refused (OFFLINE), the wallbox keeps charging', () {
      final w = charging();
      w.advanceSim(const Duration(minutes: 1));
      w.loseLink(const Duration(minutes: 5));
      expect(w.label, DataLabel.offline);
      expect(w.handle(sim(WallboxCommand.pauseCharging)).rejection, CommandRejection.offline);
      final e = w.summary()!.energyWh;
      w.advanceSim(const Duration(minutes: 4));
      expect(w.state, ChargingStatus.charging);
      expect(w.summary()!.energyWh, greaterThan(e));
      w.advanceSim(const Duration(minutes: 2));
      expect(w.label, DataLabel.simulated);
      expect(w.summary()!.linkLost.inMinutes, 5);
    });

    test('stale telemetry → STALE label, then SIMULATED again', () {
      final w = charging();
      w.staleTelemetry(const Duration(minutes: 3));
      expect(w.label, DataLabel.stale);
      w.advanceSim(const Duration(minutes: 3, seconds: 1));
      expect(w.label, DataLabel.simulated);
    });

    test('service: frames carry origin SIM and stop while stale or offline', () async {
      final svc = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      final frames = <WallboxTelemetry>[];
      final links = <LinkPhase>[];
      svc.telemetry.listen(frames.add);
      svc.link.listen((l) => links.add(l.phase));
      await svc.connect();
      svc.quickStart();
      await Future<void>.delayed(Duration.zero);
      expect(frames, isNotEmpty);
      expect(frames.every((f) => f.origin == DataSource.sim && f.status.measurementSource == 'SIMULATED'), isTrue);
      final n = frames.length;
      svc.staleTelemetry(const Duration(minutes: 3));
      svc.setChargerSetting(20);
      await Future<void>.delayed(Duration.zero);
      expect(frames.length, n, reason: 'no frames while stale');
      svc.loseLink(const Duration(minutes: 3));
      await Future<void>.delayed(Duration.zero);
      expect(links.last, LinkPhase.unreachable);
      svc.restoreLink();
      await Future<void>.delayed(Duration.zero);
      expect(links.last, LinkPhase.connected);
      expect(frames.length, greaterThan(n));
      await svc.dispose();
    });
  });

  test('every preset starts a session and produces SIMULATED telemetry', () {
    for (final p in SimPreset.values) {
      final w = VirtualWallbox(config: p.config);
      expect(w.quickStart().ok, isTrue, reason: p.name);
      w.advanceSim(const Duration(minutes: 30));
      expect(w.frame(1).origin, DataSource.sim, reason: p.name);
      expect(w.summary(), isNotNull, reason: p.name);
    }
  });

  test('low evening voltage (~200 V, Run 6): charges normally, no fault, no pause', () {
    final w = VirtualWallbox(config: SimPreset.lowEveningVoltage.config)..quickStart();
    w.advanceSim(const Duration(hours: 1));
    expect(w.state, ChargingStatus.charging);
    expect(w.snapshot.faults, isEmpty);
    expect(w.summary()!.pauseCount[PauseCause.undervoltage], 0);
    expect(w.summary()!.minVoltage, lessThan(207), reason: 'below the former 207 V limit, yet still charging');
  });

  group('undervoltage policy (Run 6: < 195 V for 10 s → pause; ≥ 200 V for 30 s → resume)', () {
    test('dip < 195 V: pauses (not a fault, session stays open), resumes via the normal path', () {
      final w = VirtualWallbox(config: SimPreset.egyptUndervoltageDip.config)..quickStart();
      w.advanceSim(const Duration(minutes: 4));
      expect(w.state, ChargingStatus.paused);
      expect(w.pausedByUndervoltage, isTrue);
      expect(w.contactorClosed, isFalse);
      expect(w.snapshot.faults, isEmpty);
      expect(w.handle(sim(WallboxCommand.resumeCharging)).rejection, CommandRejection.undervoltage);
      w.advanceSim(const Duration(minutes: 6));
      expect(w.state, ChargingStatus.charging, reason: 'voltage back >= 200 V for 30 s and min switch interval elapsed');
      expect(w.events.any((e) => e.message.contains('resumed automatically')), isTrue);
      final s = w.summary()!;
      expect(s.pauseCount[PauseCause.undervoltage], 1);
      expect(s.paused[PauseCause.undervoltage]!, greaterThan(const Duration(minutes: 4)));
    });

    test('a short dip below 195 V (< 10 s) does not pause', () {
      final w = charging(const SimConfig(houseProfile: HouseProfile.quiet, noisePct: 0));
      w.setVoltageOverride(193);
      w.advanceSim(const Duration(seconds: 8));
      w.setVoltageOverride(230);
      w.advanceSim(const Duration(minutes: 2));
      expect(w.state, ChargingStatus.charging);
      expect(w.events.where((e) => e.kind == SimEventKind.pausedByUndervoltage), isEmpty);
    });
  });

  group('comm-loss policy (Run 6)', () {
    test('link lost: session continues locally, remote control refused, card stop works', () {
      final w = charging();
      w.loseLink(const Duration(minutes: 10));
      w.advanceSim(const Duration(minutes: 2));
      expect(w.state, ChargingStatus.charging, reason: 'charging continues during the outage');
      expect(w.handle(sim(WallboxCommand.startCharging)).rejection, CommandRejection.offline);
      expect(w.handle(sim(WallboxCommand.pauseCharging)).rejection, CommandRejection.offline);
      w.presentCard(valid: true);
      expect(w.state, ChargingStatus.completed, reason: 'local RFID stop always works');
      expect(w.contactorClosed, isFalse);
      expect(w.events.any((e) => e.message.contains('stopped by card') && e.message.contains('offline')), isTrue);
      w.advanceSim(const Duration(minutes: 9));
      expect(w.events.any((e) => e.message.startsWith('RECONNECTED')), isTrue);
    });

    test('Run 7: remote STOP accepted while offline, remote START rejected while offline', () {
      final w = charging();
      w.loseLink(const Duration(minutes: 10));
      w.advanceSim(const Duration(minutes: 1));
      expect(w.label, DataLabel.offline);
      expect(w.handle(sim(WallboxCommand.resumeCharging)).rejection, CommandRejection.offline);
      final stop = w.handle(sim(WallboxCommand.stopCharging));
      expect(stop.ok, isTrue, reason: 'STOP only moves the box to a safe state');
      expect(w.state, ChargingStatus.completed);
      expect(w.contactorClosed, isFalse);
      expect(w.handle(sim(WallboxCommand.requestAuthorization)).rejection, CommandRejection.offline);
      expect(w.handle(sim(WallboxCommand.startCharging)).rejection, CommandRejection.offline);
      w.advanceSim(const Duration(minutes: 10));
      expect(w.handle(sim(WallboxCommand.requestAuthorization)).ok, isTrue, reason: 'online again: control accepted');
    });
  });

  test('charger setting is a manual portable-charger value, capped at 20 A', () {
    final w = charging();
    w.setChargerSetting(32);
    expect(w.snapshot.chargerSettingA, 20);
    w.advanceSim(const Duration(minutes: 1));
    expect(w.measurements.current, closeTo(20, 0.1));
    expect(w.events.last.message, contains('not a wallbox command'));
  });
}
