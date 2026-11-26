import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/cloud/cloud.dart';

/// Scripted cloud relay.
class _FakeCloud implements CloudHttp {
  final requests = <(String, String, Map<String, dynamic>?)>[];
  Map<String, dynamic>? state;
  int stateCode = 200;
  String commandOutcome = 'ok';
  String? commandReason;
  Map<String, dynamic>? commandData;

  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    requests.add((method, url.path, body));
    switch (url.path) {
      case '/api/app/pair':
        return body?['code'] == '12345678'
            ? (200, {'ok': true, 'token': 'tok_${'x' * 40}', 'deviceId': 'WB-001', 'name': 'Garage Wallbox'})
            : (401, {'ok': false, 'reason': 'INVALID_OR_EXPIRED_CODE'});
      case '/api/app/state':
        return (stateCode, state);
      case '/api/app/command':
        if (method == 'POST') return (200, {'ok': true, 'id': body?['id'], 'status': 'pending'});
        return (200, {'ok': true, 'status': commandOutcome, 'reason': commandReason, 'data': commandData});
    }
    return (404, null);
  }
}

Map<String, dynamic> _tele(String state, {String? authId}) => {
      'v': 1,
      'type': 'telemetry',
      'device': {'id': 'WB-001', 'name': 'Garage Wallbox', 'fw': '1.0.0-sim', 'bootId': 'c0ffee01', 'uptimeS': 5},
      'power': {'grid': true, 'backup': false},
      'charging': {'state': state, 'contactor': 'OPEN', 'rfid': 'READY', 'faults': [], 'authId': ?authId},
      'sensors': {'voltage': 'OK', 'current': 'OK'},
      'measurements': {'voltageV': 230.0, 'currentA': 0.0, 'powerW': 0.0, 'energyWh': 0, 'frequencyHz': 50.0, 'powerFactor': null},
      'session': null,
    };

void main() {
  final base = Uri.parse('https://relay.example');

  test('pairing returns a token for the code shown on the wallbox; wrong codes fail with a readable error', () async {
    final cloud = _FakeCloud();
    final r = await RemoteWallboxService.pair(cloud, base, '1234-5678');
    expect(r.deviceId, 'WB-001');
    expect(r.token, startsWith('tok_'));
    expect(() => RemoteWallboxService.pair(cloud, base, '0000-0000'), throwsA(isA<StateError>()));
    expect(() => RemoteWallboxService.pair(cloud, base, '123'), throwsA(isA<StateError>()));
  });

  test('online wallbox → connected + telemetry (incl. authId/bootId); offline wallbox → not live', () async {
    final cloud = _FakeCloud()..state = {'ok': true, 'device': {'online': true}, 'telemetry': _tele('READY', authId: 'a1b2c3d4')};
    final svc = RemoteWallboxService(baseUrl: base, token: 't' * 40, http: cloud, pollEvery: const Duration(hours: 1));
    final links = <LinkPhase>[];
    final teles = <WallboxTelemetry>[];
    svc.link.listen((l) => links.add(l.phase));
    svc.telemetry.listen(teles.add);
    await svc.connect();
    await Future<void>.delayed(Duration.zero);
    expect(links.last, LinkPhase.connected);
    expect(teles.single.chargingStatus, ChargingStatus.ready);
    expect(teles.single.status.authId, 'a1b2c3d4');
    expect(teles.single.status.bootId, 'c0ffee01');

    cloud.state = {'ok': true, 'device': {'online': false}, 'telemetry': _tele('IDLE')};
    await svc.disconnect();
    await svc.connect();
    await Future<void>.delayed(Duration.zero);
    expect(links.last, isNot(LinkPhase.connected));
    expect(svc.lastError, contains('offline'));
    await svc.dispose();
  });

  test('revoked/unknown token → disconnected with a pairing hint', () async {
    final cloud = _FakeCloud()..stateCode = 401;
    final svc = RemoteWallboxService(baseUrl: base, token: 't' * 40, http: cloud, pollEvery: const Duration(hours: 1));
    final links = <LinkPhase>[];
    svc.link.listen((l) => links.add(l.phase));
    await svc.connect();
    await Future<void>.delayed(Duration.zero);
    expect(links.last, LinkPhase.disconnected);
    expect(svc.lastError, contains('Pair'));
    await svc.dispose();
  });

  test('START carries the local authorization (authId) and waits for the wallbox acknowledgement', () async {
    final cloud = _FakeCloud()..state = {'ok': true, 'device': {'online': true}, 'telemetry': _tele('READY', authId: 'a1b2c3d4')};
    final svc = RemoteWallboxService(baseUrl: base, token: 't' * 40, http: cloud, pollEvery: const Duration(hours: 1));
    final r = await svc.startCharging(authId: 'a1b2c3d4');
    expect(r.ok, isTrue);
    final post = cloud.requests.firstWhere((q) => q.$1 == 'POST' && q.$2 == '/api/app/command');
    expect(post.$3?['cmd'], 'START_CHARGING');
    expect(post.$3?['args'], {'authId': 'a1b2c3d4'});
    expect(post.$3?['id'], startsWith('app-'));
    await svc.dispose();
  });

  test('wallbox rejection reasons and expiry are reported, never treated as success', () async {
    final cloud = _FakeCloud()
      ..commandOutcome = 'rejected'
      ..commandReason = 'STALE_AUTHORIZATION';
    final svc = RemoteWallboxService(baseUrl: base, token: 't' * 40, http: cloud, pollEvery: const Duration(hours: 1));
    var r = await svc.startCharging(authId: 'deadbeef');
    expect(r.ok, isFalse);
    expect(r.rejection, CommandRejection.staleAuthorization);
    cloud.commandOutcome = 'expired';
    r = await svc.stopCharging();
    expect(r.ok, isFalse);
    expect(r.rejection, CommandRejection.timeout);
    await svc.dispose();
  });

  test('data commands (sessions) come back through the acknowledgement', () async {
    final cloud = _FakeCloud()
      ..commandData = {
        'sessions': [
          {'id': 'S-02421', 'startAgoS': 600, 'durationS': 300, 'endAgoS': 300, 'energyWh': 1200, 'avgPowerW': 7000, 'peakPowerW': 7400,
            'auth': 'RFID', 'user': 'Owner', 'status': 'STOPPED_BY_USER'},
        ],
      };
    final svc = RemoteWallboxService(baseUrl: base, token: 't' * 40, http: cloud, pollEvery: const Duration(hours: 1));
    final list = await svc.fetchSessions();
    expect(list.single.sessionId, 'S-02421');
    expect(list.single.energyWh, 1200);
    await svc.dispose();
  });
}
