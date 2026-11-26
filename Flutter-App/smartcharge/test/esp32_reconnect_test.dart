import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/esp32/esp32_transport.dart';
import 'package:smartcharge/services/esp32/esp32_wallbox_service.dart';

/// Transport that fails to connect and whose close() never completes —
/// what a StreamController without listener does on close().
class _UnreachableTransport implements Esp32Transport {
  _UnreachableTransport(this.onOpen);
  final void Function() onOpen;

  @override
  String get label => 'fake';
  @override
  Stream<Map<String, dynamic>> get frames => const Stream.empty();
  @override
  Future<void> open() async {
    onOpen();
    throw StateError('refused');
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {}
  @override
  Future<void> close() => Completer<void>().future; // never completes
}

/// Transport that connects, streams nothing, and drops when told to.
class _DroppingTransport implements Esp32Transport {
  final ctrl = StreamController<Map<String, dynamic>>();
  @override
  String get label => 'fake';
  @override
  Stream<Map<String, dynamic>> get frames => ctrl.stream;
  @override
  Future<void> open() async {}
  @override
  Future<void> send(Map<String, dynamic> frame) async {}
  @override
  Future<void> close() async => ctrl.close();
}

void main() {
  test('keeps retrying even if a transport close() never completes', () async {
    var attempts = 0;
    final svc = Esp32WallboxService(transportFactory: () => _UnreachableTransport(() => attempts++));
    await svc.connect();
    await Future<void>.delayed(const Duration(milliseconds: 3600));
    expect(attempts, greaterThanOrEqualTo(2), reason: 'reconnect loop must not hang on close()');
    await svc.disconnect();
  });

  test('after a live link drops, the app reports UNREACHABLE (offline) while retrying', () async {
    final first = _DroppingTransport();
    var n = 0;
    final phases = <LinkPhase>[];
    final svc = Esp32WallboxService(
      transportFactory: () => n++ == 0 ? first : _UnreachableTransport(() {}),
    );
    svc.link.listen((l) => phases.add(l.phase));
    await svc.connect();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(phases.last, LinkPhase.connected);
    phases.clear();
    await first.ctrl.close(); // wallbox goes away
    await Future<void>.delayed(const Duration(milliseconds: 3600));
    expect(phases, isNotEmpty);
    expect(phases, isNot(contains(LinkPhase.connecting)),
        reason: 'retries after a drop should read as offline, not as a fresh "connecting"');
    expect(phases.where((p) => p == LinkPhase.unreachable).length, greaterThanOrEqualTo(2));
    await svc.disconnect();
  });
}
