import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/di/app_scope.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/screens/charging/start_charging_sheet.dart';
import 'package:smartcharge/services/wallbox_service.dart';

/// Wallbox fake that records every command the sheet sends.
class _Wallbox implements WallboxService {
  final link$ = StreamController<LinkState>.broadcast();
  final telemetry$ = StreamController<WallboxTelemetry>.broadcast();
  final events$ = StreamController<SystemEvent>.broadcast();
  final rfid$ = StreamController<RfidEvent>.broadcast();
  final starts = <String?>[];
  int cancels = 0;
  String bootId = 'B1';

  void tele(ChargingStatus s, RfidState r, {String? authId}) => telemetry$.add(WallboxTelemetry(
        status: WallboxStatus.unknown.copyWith(
          deviceId: 'WB-001',
          gridAvailable: true,
          rfidState: r,
          voltageSensorStatus: SensorStatus.ok,
          currentSensorStatus: SensorStatus.ok,
          authId: authId,
          bootId: bootId,
        ),
        chargingStatus: s,
        measurements: ElectricalMeasurements(timestamp: DateTime.now(), voltage: 230, current: 0),
      ));

  @override
  String get transportLabel => 'fake';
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
  Future<CommandResult> cancelAuthorization() async {
    cancels++;
    return const CommandResult.ok();
  }

  @override
  Future<CommandResult> startCharging({String? authId}) async {
    starts.add(authId);
    return const CommandResult.ok();
  }

  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async => const [];
  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async => const [];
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
  late AppServices services;
  late _Wallbox wb;

  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      services = await AppServices.bootstrap();
      wb = _Wallbox();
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
  }

  Future<void> push(WidgetTester tester, void Function() frames) async {
    await tester.runAsync(() async {
      frames();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }

  Future<void> grant(WidgetTester tester, String authId) async {
    await push(tester, () => wb.tele(ChargingStatus.authenticating, RfidState.ready));
    await tester.pump(const Duration(milliseconds: 300));
    // The sheet's verified → preparing → ready timers start in the real zone
    // (they are created by the stream listener), so let real time pass.
    await tester.runAsync(() async {
      wb.tele(ChargingStatus.ready, RfidState.authenticated, authId: authId);
      await Future<void>.delayed(const Duration(milliseconds: 2600));
    });
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  String texts(WidgetTester tester) => tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).join(' | ');

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    services.cost.dispose();
    services.wallbox.dispose();
  }

  testWidgets('card granted but no user press → no START; the press sends START with the granted authId',
      (tester) async {
    await open(tester);
    await grant(tester, 'a1b2c3d4');
    expect(find.text('READY TO CHARGE'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(wb.starts, isEmpty, reason: 'START must never be sent automatically');

    await tester.tap(find.text('START CHARGING'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(wb.starts, ['a1b2c3d4']);
    await close(tester);
  });

  testWidgets('no START press within 60 s → flow times out, authorization cancelled, no START', (tester) async {
    await open(tester);
    await grant(tester, 'feedface');
    expect(find.text('READY TO CHARGE'), findsOneWidget);
    await tester.pump(const Duration(seconds: 61));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('No START within 60 s'), findsOneWidget);
    expect(wb.cancels, 1);
    expect(wb.starts, isEmpty);
    await close(tester);
  });

  testWidgets('ESP32 reboot (new boot ID) cancels the flow; a later card grant never starts', (tester) async {
    await open(tester);
    wb.bootId = 'B2'; // wallbox rebooted
    await push(tester, () => wb.tele(ChargingStatus.authenticationRequired, RfidState.ready));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('wallbox restarted'), findsOneWidget, reason: texts(tester));

    await grant(tester, '0badc0de'); // someone taps a card afterwards
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('READY TO CHARGE'), findsNothing);
    expect(wb.starts, isEmpty);
    await close(tester);
  });

  testWidgets('disconnect cancels the flow; after reconnect + card grant nothing is started', (tester) async {
    await open(tester);
    await push(tester, () => wb.link$.add(const LinkState(LinkPhase.disconnected)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('interrupted'), findsOneWidget, reason: texts(tester));

    await push(tester, () => wb.link$.add(const LinkState(LinkPhase.connected)));
    await grant(tester, '12345678');
    await tester.pump(const Duration(seconds: 5));
    expect(wb.starts, isEmpty);
    await close(tester);
  });

  testWidgets('closing the sheet while waiting for the card cancels the wallbox authorization', (tester) async {
    await open(tester);
    expect(wb.cancels, 0);
    await tester.pumpWidget(const SizedBox()); // sheet swiped away / navigated off
    expect(wb.cancels, 1);
    expect(wb.starts, isEmpty);
    services.cost.dispose();
    services.wallbox.dispose();
  });
}
