// Isolation proof: the Simulator cannot reach GPIO / relay / contactor /
// physical charging commands.
//
// 1. Structural: no file reachable from the simulator package (or the
//    Simulator screen) imports the ESP32 transport, the cloud relay, the
//    physical command gate or the DI root that constructs them. The Twin and
//    the Simulator do not import each other.
// 2. Behavioural: the physical command path (ESP32 service, cloud service,
//    controller) rejects and logs every SIM-origin command before anything is
//    sent; REAL-origin commands still go through (positive control).

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/cloud/cloud.dart';
import 'package:smartcharge/services/esp32/esp32_transport.dart';
import 'package:smartcharge/services/esp32/esp32_wallbox_service.dart';
import 'package:smartcharge/services/physical/command_gate.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/measurement_history.dart';
import 'package:smartcharge/state/wallbox_controller.dart';

/// Transitive closure of `lib/` files imported by [roots].
Set<String> closure(List<String> roots) {
  final seen = <String>{};
  final todo = [...roots];
  final re = RegExp(r'''^\s*(?:import|export)\s+'([^']+)'.*;''', multiLine: true);
  while (todo.isNotEmpty) {
    final f = todo.removeLast().replaceAll('\\', '/');
    if (!seen.add(f)) continue;
    final src = File(f).readAsStringSync();
    for (final m in re.allMatches(src)) {
      final u = m.group(1)!;
      if (u.startsWith('dart:') || (u.startsWith('package:') && !u.startsWith('package:smartcharge/'))) continue;
      final path = u.startsWith('package:smartcharge/')
          ? 'lib/${u.substring('package:smartcharge/'.length)}'
          : File(f).parent.uri.resolve(u).toFilePath(windows: false);
      todo.add(_rel(path));
    }
  }
  return seen;
}

String _rel(String p) {
  final n = p.replaceAll('\\', '/');
  final i = n.lastIndexOf('lib/');
  return i < 0 ? n : n.substring(i);
}

List<String> dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .map((f) => _rel(f.path))
    .toList();

const physical = ['lib/services/esp32/', 'lib/services/cloud/', 'lib/services/physical/', 'lib/core/di/'];

Iterable<String> offenders(Set<String> files, List<String> forbidden) =>
    files.where((f) => forbidden.any((p) => f.startsWith(p)));

/// Connected transport that records frames and acks every command.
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
  Iterable<String> get commands => sent.map((f) => f['cmd'] as String);
}

class _RecordingCloud implements CloudHttp {
  final posts = <Map<String, dynamic>>[];
  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    if (method == 'POST' && url.path == '/api/app/command') {
      posts.add(body!);
      return (200, {'ok': true, 'status': 'pending'});
    }
    if (url.path == '/api/app/command') return (200, {'ok': true, 'status': 'ok'});
    return (404, null);
  }
}

void main() {
  group('structural isolation (import graph)', () {
    test('the simulator package has no import path to any physical service, the DI root or the Twin', () {
      final files = closure(dartFiles('lib/simulator'));
      expect(files, contains('lib/simulator/virtual_wallbox.dart'));
      expect(offenders(files, [...physical, 'lib/twin/', 'lib/state/', 'lib/comparison/']).toList(), isEmpty);
    });

    test('the Simulator screen and banner cannot reach a physical service', () {
      final files = closure(['lib/screens/simulator/simulator_screen.dart', 'lib/screens/simulator/simulation_banner.dart']);
      expect(offenders(files, physical).toList(), isEmpty);
    });

    test('the Twin forecast never reads the Simulator; shared math has no service/UI dependency', () {
      expect(offenders(closure(['lib/twin/session_forecast.dart']), ['lib/simulator/', ...physical]).toList(), isEmpty);
      expect(offenders(closure(dartFiles('lib/domain')), ['lib/simulator/', 'lib/twin/', 'lib/services/', 'lib/state/', 'lib/screens/'])
          .toList(), isEmpty);
    });

    test('only the physical services and the gate mention the GPIO path; no simulator file does', () {
      for (final f in dartFiles('lib/simulator')) {
        final src = File(f).readAsStringSync();
        expect(src.contains('Esp32WallboxService') || src.contains('RemoteWallboxService') || src.contains('PhysicalCommandGate'),
            isFalse, reason: f);
      }
    });
  });

  group('SIM-origin commands are rejected by the physical path', () {
    setUp(PhysicalCommandGate.clearLog);

    test('ESP32 service: SIM START never reaches the transport; REAL START does', () async {
      final t = _RecordingTransport();
      final svc = Esp32WallboxService(transportFactory: () => t);
      await svc.connect();
      await Future<void>.delayed(Duration.zero);
      for (final c in WallboxCommand.values) {
        final r = await svc.execute(CommandRequest(c, origin: DataSource.sim, authId: 'a1'));
        expect(r.rejection, CommandRejection.simOriginRejected, reason: c.wire);
      }
      expect(t.sent, isEmpty, reason: 'not a single byte reached the ESP32');
      expect(PhysicalCommandGate.rejections.length, WallboxCommand.values.length);
      expect(PhysicalCommandGate.rejections.first.toString(), contains('REJECTED ${WallboxCommand.values.first.wire} origin=SIM path=ESP32 Wi-Fi'));

      final ok = await svc.execute(const CommandRequest(WallboxCommand.startCharging, origin: DataSource.real, authId: 'a1'));
      expect(ok.ok, isTrue);
      expect(t.commands, ['START_CHARGING']);
      await svc.disconnect();
    });

    test('cloud relay: SIM commands are never posted; REAL commands carry origin REAL', () async {
      final http = _RecordingCloud();
      final svc = RemoteWallboxService(baseUrl: Uri.parse('https://relay.test'), token: 't' * 40, http: http);
      final r = await svc.execute(const CommandRequest(WallboxCommand.startCharging, origin: DataSource.sim));
      expect(r.rejection, CommandRejection.simOriginRejected);
      expect(http.posts, isEmpty);
      expect(PhysicalCommandGate.rejections.single.path, 'Cloud relay');
      await svc.stopCharging();
      expect(http.posts.single['origin'], 'REAL');
      expect(http.posts.single['cmd'], 'STOP_CHARGING');
      await svc.dispose();
    });

    test('controller in simulator mode stamps SIM: a mis-attached physical service rejects every command', () async {
      SharedPreferences.setMockInitialValues({'connMode': ConnectionMode.simulator.index});
      final settings = await AppSettings.load();
      final c = WallboxController(history: MeasurementHistory(), settings: settings);
      final t = _RecordingTransport();
      await c.attach(Esp32WallboxService(transportFactory: () => t));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.commandOrigin, DataSource.sim);
      for (final r in [
        await c.startCharging(authId: 'x'),
        await c.stopCharging(),
        await c.pauseCharging(),
        await c.resumeCharging(),
        await c.requestAuthorization(),
        await c.updateConfig(const WallboxConfig(currentLimitA: 25)),
      ]) {
        expect(r.rejection, CommandRejection.simOriginRejected);
      }
      expect(t.commands.where((x) => !x.startsWith('GET_')), isEmpty, reason: 'only read-only queries were sent');
      await c.service!.disconnect();
    });

    test('driving every simulator action and preset produces zero physical traffic', () async {
      final t = _RecordingTransport();
      final physicalSvc = Esp32WallboxService(transportFactory: () => t);
      await physicalSvc.connect();
      final sim = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
      await sim.connect();
      for (final p in SimPreset.values) {
        sim.applyPreset(p);
      }
      sim.quickStart();
      for (final c in WallboxCommand.values) {
        await sim.command(c);
      }
      for (final a in SimAbnormal.values) {
        sim.triggerAbnormal(a);
      }
      sim
        ..setChargerSetting(20)
        ..setVoltageOverride(200)
        ..setNoise(noisePct: 5, driftPctPerHour: 3)
        ..houseSpike(30, const Duration(minutes: 1))
        ..loseLink(const Duration(minutes: 1))
        ..restoreLink()
        ..staleTelemetry(const Duration(minutes: 1))
        ..cutGrid()
        ..restoreGrid()
        ..reset();
      expect(t.sent, isEmpty);
      expect(PhysicalCommandGate.rejections, isEmpty, reason: 'nothing even attempted the physical path');
      await sim.dispose();
      await physicalSvc.disconnect();
    });
  });
}
