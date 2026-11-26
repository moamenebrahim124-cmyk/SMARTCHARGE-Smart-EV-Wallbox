// Run 2 — no path from the assistant workflow to real hardware.
//
// 1. Structural: nothing reachable from lib/assistant/** or the assistant
//    screen imports the ESP32 / cloud wallbox services, the physical command
//    gate, the DI root or the WallboxController.
// 2. Behavioural: with a physical wallbox attached (not simulator mode) the
//    assistant cannot execute; every command the assistant's simulator run
//    produces is SIM-origin, and the physical path rejects SIM-origin
//    commands without sending anything.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/assistant/assistant_controller.dart';
import 'package:smartcharge/assistant/assistant_intent.dart';
import 'package:smartcharge/assistant/goal.dart';
import 'package:smartcharge/assistant/sim_bridge.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/services/esp32/esp32_transport.dart';
import 'package:smartcharge/services/esp32/esp32_wallbox_service.dart';
import 'package:smartcharge/services/physical/command_gate.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/wallbox_controller.dart';

import 'sim_isolation_test.dart' as iso;

class _RecordingTransport implements Esp32Transport {
  final sent = <Map<String, dynamic>>[];
  final _frames = StreamController<Map<String, dynamic>>();
  @override
  String get label => 'recording';
  @override
  Stream<Map<String, dynamic>> get frames => _frames.stream;
  @override
  Future<void> open() async {}
  @override
  Future<void> send(Map<String, dynamic> frame) async {
    sent.add(frame);
    scheduleMicrotask(() => _frames.add({'type': 'ack', 'id': frame['id'], 'ok': true}));
  }

  @override
  Future<void> close() async => _frames.close();
}

final t0 = DateTime(2026, 10, 26, 21);

void main() {
  test('import graph: the assistant cannot reach a physical service, the gate, the DI root or the controller', () {
    final files = iso.closure([...iso.dartFiles('lib/assistant'), ...iso.dartFiles('lib/screens/assistant')]);
    expect(files, contains('lib/assistant/assistant_controller.dart'));
    expect(files, contains('lib/simulator/virtual_wallbox_service.dart'), reason: 'the Simulator is the only execution target');
    expect(iso.offenders(files, [...iso.physical, 'lib/state/wallbox_controller.dart', 'lib/state/']).toList(), isEmpty);
    for (final f in [...iso.dartFiles('lib/assistant'), ...iso.dartFiles('lib/screens/assistant')]) {
      final src = File(f).readAsStringSync();
      for (final banned in ['Esp32WallboxService', 'RemoteWallboxService', 'PhysicalCommandGate', 'WallboxController', 'DataSource.real']) {
        expect(src.contains(banned), isFalse, reason: '$f mentions $banned');
      }
    }
    // The Simulator screen opens the assistant only through an injected callback.
    expect(iso.offenders(iso.closure(['lib/screens/simulator/simulator_screen.dart']), ['lib/assistant/', 'lib/screens/assistant/']).toList(), isEmpty);
  });

  test('physical wallbox attached → the assistant has no simulator, cannot execute, sends nothing', () async {
    SharedPreferences.setMockInitialValues({'connMode': ConnectionMode.esp32.index});
    final settings = await AppSettings.load();
    final wallbox = WallboxController(history: MeasurementHistory(), settings: settings);
    final t = _RecordingTransport();
    await wallbox.attach(Esp32WallboxService(transportFactory: () => t));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final before = t.sent.where((f) => f['cmd'] is String && !(f['cmd'] as String).startsWith('GET_')).length;

    // Same wiring as the DI root: only a VirtualWallboxControl is ever handed over.
    VirtualWallboxControl? sim() => wallbox.service is VirtualWallboxControl ? wallbox.service as VirtualWallboxControl : null;
    final c = AssistantController(
      intents: null,
      simulator: sim,
      clock: () => t0,
      contextFor: (now) => planContextFor(const SimConfig(), now: now, currentChargerSettingA: 16, tariff: ElectricityTariff.egyptResidential2026),
    );
    c.submitManual(const GoalDraft(targetKwh: 10, noDeadline: true), AssistantIntentKind.setGoal);
    expect(c.result, isNotNull);
    expect(c.simulatorAvailable, isFalse);
    expect(c.execute(c.approveFromConfirmationButton('NOW')).rejection, ExecutionRejection.notSimulatorMode);
    for (final e in SimEventRequest.values) {
      expect(c.runEvent(c.approveEventFromButton(e)).rejection, ExecutionRejection.notSimulatorMode);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final after = t.sent.where((f) => f['cmd'] is String && !(f['cmd'] as String).startsWith('GET_')).length;
    expect(after, before, reason: 'not a single command frame reached the ESP32');
    await wallbox.service!.disconnect();
  });

  test('every command of an assistant run is SIM-origin; the physical gate rejects such commands, nothing sent', () async {
    PhysicalCommandGate.clearLog();
    final sim = VirtualWallboxService();
    final c = AssistantController(
      intents: null,
      simulator: () => sim,
      clock: () => t0,
      contextFor: (now) => planContextFor(sim.config, now: now, currentChargerSettingA: 16, tariff: ElectricityTariff.egyptResidential2026),
    );
    c.submitManual(GoalDraft(targetKwh: 10, deadline: DateTime(2026, 10, 27, 7)), AssistantIntentKind.setGoal);
    expect(c.execute(c.approveFromConfirmationButton('NOW')).ok, isTrue);
    for (final e in SimEventRequest.values) {
      expect(c.runEvent(c.approveEventFromButton(e)).ok, isTrue);
    }
    sim.engine.advanceSim(const Duration(hours: 4));
    // The engine refuses REAL-origin commands (Run 1); the assistant never builds one.
    expect(sim.engine.handle(const CommandRequest(WallboxCommand.stopCharging, origin: DataSource.real)).ok, isFalse);

    // A physical service connected at the same time sees nothing, and refuses SIM-origin requests.
    final t = _RecordingTransport();
    final physical = Esp32WallboxService(transportFactory: () => t);
    await physical.connect();
    await Future<void>.delayed(Duration.zero);
    for (final cmd in [WallboxCommand.startCharging, WallboxCommand.stopCharging, WallboxCommand.setConfig]) {
      final r = await physical.execute(CommandRequest(cmd, origin: DataSource.sim));
      expect(r.rejection, CommandRejection.simOriginRejected);
    }
    expect(t.sent, isEmpty);
    expect(PhysicalCommandGate.rejections, hasLength(3));
    await physical.disconnect();
  });
}
