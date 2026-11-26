import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/esp32/esp32_transport.dart';
import 'package:smartcharge/services/esp32/esp32_wallbox_service.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/wallbox_controller.dart';
import 'package:smartcharge/widgets/common/status_presentation.dart';

Map<String, dynamic> _frame(int seq) => {
      'v': 1,
      'type': 'telemetry',
      'seq': seq,
      'ts': 0,
      'device': {
        'id': 'WB-001', 'name': 'Garage Wallbox', 'fw': '1.0.0-sim', 'rssi': 0, 'uptimeS': 83, 'source': 'SIMULATED',
        'hw': {'measurement': 'SIMULATED', 'contactor': 'SIMULATED', 'rfid': 'MFRC522'},
        'config': {'currentLimitA': 20, 'autoStopWh': 0, 'ct': 'SCT-013-030'},
      },
      'power': {'grid': true, 'backup': false},
      'charging': {'state': 'IDLE', 'contactor': 'OPEN', 'rfid': 'READY', 'faults': <String>[]},
      'sensors': {'voltage': 'OK', 'current': 'OK'},
      'measurements': {'voltageV': 230.1, 'currentA': 0, 'powerW': 0, 'energyWh': 0, 'frequencyHz': 49.99, 'powerFactor': null},
      'session': null,
    };

/// Live transport the test can feed and drop.
class _Live implements Esp32Transport {
  final ctrl = StreamController<Map<String, dynamic>>();
  @override
  String get label => 'fake-ws';
  @override
  Stream<Map<String, dynamic>> get frames => ctrl.stream;
  @override
  Future<void> open() async {}
  @override
  Future<void> send(Map<String, dynamic> frame) async {}
  @override
  Future<void> close() async => unawaited(ctrl.close());
}

class _Refused implements Esp32Transport {
  @override
  String get label => 'fake-ws';
  @override
  Stream<Map<String, dynamic>> get frames => const Stream.empty();
  @override
  Future<void> open() async => throw StateError('404');
  @override
  Future<void> send(Map<String, dynamic> frame) async {}
  @override
  Future<void> close() async {}
}

void main() {
  test('real ESP32 telemetry frame (incl. additive hw fields) decodes', () {
    // Exact frame captured from the ESP32 serial log (MFRC522 build).
    expect(() => _frame(2), returnsNormally);
  });

  test('controller returns to LIVE after drop → refused retries → reconnect with telemetry', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await AppSettings.load();
    final c = WallboxController(history: MeasurementHistory(), settings: settings);

    final first = _Live();
    final second = _Live();
    var n = 0;
    final svc = Esp32WallboxService(transportFactory: () {
      final k = n++;
      if (k == 0) return first;
      if (k < 3) return _Refused(); // API suspended: two refused attempts
      return second;
    });
    await c.attach(svc);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    first.ctrl.add(_frame(1));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(displayStateOf(c), DisplayState.available, reason: 'live before the drop');

    await first.ctrl.close(); // wallbox API goes away
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(displayStateOf(c), DisplayState.offline);

    // Wait through the backoff (1 s + 2 s) until the third attempt connects.
    for (var i = 0; i < 80 && n < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(n, 4, reason: 'reconnected on the 4th transport');
    // What the UI sees: the display state at every notification.
    final seenByUi = <DisplayState>[];
    c.addListener(() => seenByUi.add(displayStateOf(c)));
    // Like the real ESP32: telemetry arrives immediately with the link
    // (same frame content as before the drop → identical signature).
    for (var s = 2; s < 6; s++) {
      second.ctrl.add(_frame(s));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(seenByUi, isNotEmpty);
    expect(seenByUi.last, DisplayState.available,
        reason: 'UI must be notified when the link becomes live again (was stuck on "Connecting")');
    expect(c.link.phase, LinkPhase.connected);
    expect(c.hasTelemetry, isTrue);
    expect(displayStateOf(c), DisplayState.available, reason: 'must be LIVE again, not stuck on "connecting"');
    await svc.disconnect();
  });
}
