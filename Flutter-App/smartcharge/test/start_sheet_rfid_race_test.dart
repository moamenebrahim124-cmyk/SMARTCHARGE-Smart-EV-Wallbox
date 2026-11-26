import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/di/app_scope.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/screens/charging/start_charging_sheet.dart';
import 'package:smartcharge/services/wallbox_service.dart';

/// Minimal wallbox that lets the test push frames in a precise order.
class _ScriptedWallbox implements WallboxService {
  final link$ = StreamController<LinkState>.broadcast();
  final telemetry$ = StreamController<WallboxTelemetry>.broadcast();
  final events$ = StreamController<SystemEvent>.broadcast();
  final rfid$ = StreamController<RfidEvent>.broadcast();

  void tele(ChargingStatus s, RfidState r) => telemetry$.add(WallboxTelemetry(
        status: WallboxStatus.unknown.copyWith(
          deviceId: 'WB-001',
          gridAvailable: true,
          rfidState: r,
          voltageSensorStatus: SensorStatus.ok,
          currentSensorStatus: SensorStatus.ok,
        ),
        chargingStatus: s,
        measurements: ElectricalMeasurements(timestamp: DateTime.now(), voltage: 230, current: 0),
      ));

  @override
  String get transportLabel => 'scripted';
  @override
  Stream<LinkState> get link => link$.stream;
  @override
  Stream<WallboxTelemetry> get telemetry => telemetry$.stream;
  @override
  Stream<SystemEvent> get events => events$.stream;
  @override
  Stream<RfidEvent> get rfidEvents => rfid$.stream;
  @override
  Future<void> connect() async => link$.add(const LinkState(LinkPhase.connected));
  @override
  Future<CommandResult> requestAuthorization() async {
    tele(ChargingStatus.authenticationRequired, RfidState.ready);
    return const CommandResult.ok();
  }

  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async => const [];
  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async => const [];
  @override
  Future<CommandResult> cancelAuthorization() async => const CommandResult.ok();
  @override
  Future<CommandResult> startCharging({String? authId}) async => const CommandResult.ok();
  @override
  Future<CommandResult> stopCharging() async => const CommandResult.ok();
  @override
  Future<CommandResult> pauseCharging() async => const CommandResult.ok();
  @override
  Future<CommandResult> resumeCharging() async => const CommandResult.ok();
  @override
  Future<CommandResult> clearFaults() async => const CommandResult.ok();
  @override
  Future<CommandResult> updateConfig(WallboxConfig config) async => const CommandResult.ok();
  @override
  Future<ChargingSession?> fetchSession(String sessionId) async => null;
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  testWidgets('RFID denied stays denied when an event frame arrives before the next telemetry (ESP32 ordering)',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late AppServices services;
    late _ScriptedWallbox wb;
    await tester.runAsync(() async {
      services = await AppServices.bootstrap();
      wb = _ScriptedWallbox();
      await services.wallbox.attach(wb);
      wb.tele(ChargingStatus.completed, RfidState.ready);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });

    await tester.pumpWidget(AppScope(
      services: services,
      child: MaterialApp(theme: AppTheme.dark(), home: const Scaffold(body: StartChargingSheet())),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('READY FOR AUTHENTICATION'), findsOneWidget);

    // Card tapped at the wallbox → AUTHENTICATING telemetry.
    await tester.runAsync(() async {
      wb.tele(ChargingStatus.authenticating, RfidState.ready);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('VERIFYING CARD'), findsOneWidget);

    // ESP32 wire order, each frame in its own task: rfid → event → telemetry.
    await tester.runAsync(() async {
      wb.rfid$.add(RfidEvent(result: RfidResult.denied, timestamp: DateTime.now()));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      wb.events$.add(SystemEvent(
          eventId: 'E-1', timestamp: DateTime.now(), type: SystemEventType.rfidDenied, severity: EventSeverity.warning, message: 'denied'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      wb.tele(ChargingStatus.authenticationRequired, RfidState.denied);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400)); // let the cross-fade finish
    expect(find.text('ACCESS DENIED'), findsOneWidget);
    expect(find.text('VERIFYING CARD'), findsNothing);
  });
}
