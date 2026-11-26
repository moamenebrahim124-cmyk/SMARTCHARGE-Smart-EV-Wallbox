import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/mock/mock_wallbox_service.dart';

/// State-machine behaviour the real firmware must also follow.
void main() {
  late MockWallboxService svc;
  late List<WallboxTelemetry> frames;

  WallboxTelemetry last() => frames.last;

  setUp(() async {
    svc = MockWallboxService(startWithActiveSession: false, random: math.Random(1), tick: const Duration(milliseconds: 50));
    frames = [];
    svc.telemetry.listen(frames.add);
    await svc.connect();
  });

  tearDown(() => svc.dispose());

  Future<void> authorize() async {
    expect((await svc.requestAuthorization()).ok, isTrue);
    svc.presentCard(valid: true);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(last().chargingStatus, ChargingStatus.ready);
  }

  test('start is refused without RFID authorization', () async {
    final r = await svc.startCharging();
    expect(r.rejection, CommandRejection.notAuthorized);
  });

  test('RFID → start → charging closes the contactor', () async {
    await authorize();
    expect((await svc.startCharging()).ok, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(last().chargingStatus, ChargingStatus.charging);
    expect(last().status.contactorState, ContactorState.closed);
    expect(last().activeSession, isNotNull);
  });

  test('unknown card is denied', () async {
    await svc.requestAuthorization();
    svc.presentCard(valid: false);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(last().chargingStatus, ChargingStatus.authenticationRequired);
    expect(last().status.rfidState, RfidState.denied);
  });

  test('grid loss stops charging, backup powers electronics only, no auto-resume', () async {
    await authorize();
    await svc.startCharging();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    svc.cutGrid();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(last().chargingStatus, ChargingStatus.gridOff);
    expect(last().status.backupActive, isTrue);
    expect(last().status.contactorState, ContactorState.open);
    expect(last().measurements.current, 0);
    expect(last().activeSession, isNull);
    expect((await svc.startCharging()).rejection, CommandRejection.gridUnavailable);

    svc.restoreGrid();
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    expect(last().status.gridAvailable, isTrue);
    expect(last().status.backupActive, isFalse);
    expect(last().chargingStatus, ChargingStatus.idle); // not charging again
    expect(last().status.contactorState, ContactorState.open);

    final history = await svc.fetchSessions();
    expect(history.first.finalStatus, SessionFinalStatus.gridLoss);
  });

  test('sensor fault trips an active session and blocks new starts', () async {
    await authorize();
    await svc.startCharging();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    svc.injectFault(FaultCode.currentSensor);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(last().chargingStatus, ChargingStatus.fault);
    expect(last().status.contactorState, ContactorState.open);
    expect(last().measurements.current, isNull);
    expect((await svc.requestAuthorization()).rejection, CommandRejection.activeFault);
  });
}
