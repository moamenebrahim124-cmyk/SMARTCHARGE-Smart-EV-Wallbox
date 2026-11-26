import 'dart:async';
import 'dart:math';

import '../../models/models.dart';
import '../physical/command_gate.dart';
import '../esp32/esp32_codec.dart';
import '../wallbox_service.dart';
import 'cloud_http.dart';

/// The wallbox over the internet, through the SmartCharge cloud relay.
///
/// * State: polls `GET /api/app/state` (≈2 s) — the latest telemetry the
///   ESP32 uploaded plus whether the wallbox is online.
/// * Commands: `POST /api/app/command` with a unique id, then polls
///   `GET /api/app/command?id=` until the ESP32 acknowledged (or it expired).
///   The ESP32 validates every command exactly like a local one: START needs
///   the authorization issued by the local RFID card (authId).
/// * Auth: app token from pairing (one-time code shown on the wallbox).
class RemoteWallboxService implements WallboxService, PhysicalCommandPort {
  static const _gatePath = 'Cloud relay';

  RemoteWallboxService({required this.baseUrl, required this.token, required this.http, this.pollEvery = const Duration(seconds: 2)});

  final Uri baseUrl;
  final String token;
  final CloudHttp http;
  final Duration pollEvery;

  static const commandWait = Duration(seconds: 15);

  final _link = StreamController<LinkState>.broadcast();
  final _telemetry = StreamController<WallboxTelemetry>.broadcast();
  final _events = StreamController<SystemEvent>.broadcast();
  final _rfid = StreamController<RfidEvent>.broadcast();
  Timer? _poll;
  bool _wanted = false;
  LinkPhase _phase = LinkPhase.disconnected;
  final _rnd = Random.secure();
  final String _idPrefix = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  int _cmdNo = 0;

  @override
  String get transportLabel => 'Internet · Cloud relay';
  @override
  Stream<LinkState> get link => _link.stream;
  @override
  Stream<WallboxTelemetry> get telemetry => _telemetry.stream;
  @override
  Stream<SystemEvent> get events => _events.stream;
  @override
  Stream<RfidEvent> get rfidEvents => _rfid.stream;

  Uri _u(String path, [Map<String, String>? q]) => baseUrl.replace(path: '${baseUrl.path.replaceAll(RegExp(r'/$'), '')}$path', queryParameters: q);

  /// Why the link is not live (shown in Settings → Connection), or null.
  String? lastError;

  void _setLink(LinkPhase p, [String? error]) {
    lastError = error;
    if (p == _phase) return;
    _phase = p;
    if (!_link.isClosed) _link.add(LinkState(p, transport: transportLabel, lastFrameAt: DateTime.now()));
  }

  @override
  Future<void> connect() async {
    _wanted = true;
    _setLink(LinkPhase.connecting);
    await _tick();
    _poll?.cancel();
    _poll = Timer.periodic(pollEvery, (_) => _tick());
  }

  Future<void> _tick() async {
    if (!_wanted) return;
    try {
      final (code, j) = await http.request('GET', _u('/api/app/state'), bearer: token);
      if (code == 401) return _setLink(LinkPhase.disconnected, 'Not paired (or pairing revoked). Pair again in Settings.');
      if (code != 200 || j == null) return _setLink(LinkPhase.connecting, 'Cloud relay unavailable ($code)');
      final dev = (j['device'] as Map?)?.cast<String, dynamic>() ?? const {};
      final tele = (j['telemetry'] as Map?)?.cast<String, dynamic>();
      if (dev['online'] != true || tele == null) {
        // Relay reachable, wallbox not: show it as offline (no fresh telemetry).
        return _setLink(LinkPhase.connecting, 'Wallbox offline (no internet at the wallbox)');
      }
      _setLink(LinkPhase.connected);
      if (!_telemetry.isClosed) _telemetry.add(Esp32Codec.telemetry(tele, receivedAt: DateTime.now()));
    } catch (e) {
      _setLink(LinkPhase.connecting, 'No internet connection');
    }
  }

  String _newId() => 'app-$_idPrefix-${++_cmdNo}-${_rnd.nextInt(1 << 32).toRadixString(36)}';

  /// Sends a command and waits for the wallbox's acknowledgement.
  Future<Map<String, dynamic>?> _request(WallboxCommand cmd, [Map<String, dynamic>? args]) async {
    final id = _newId();
    try {
      final (code, j) = await http.request('POST', _u('/api/app/command'), bearer: token,
          body: {'id': id, 'cmd': cmd.wire, 'origin': DataSource.real.wire, if (args != null && args.isNotEmpty) 'args': args});
      if (code == 401) return const {'ok': false, 'reason': 'NOT_CONNECTED'};
      if (code == 409) return const {'ok': false, 'reason': 'DUPLICATE'};
      if (code != 200 || j == null) return const {'ok': false, 'reason': 'TIMEOUT'};
      final end = DateTime.now().add(commandWait);
      while (DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        final (c2, s) = await http.request('GET', _u('/api/app/command', {'id': id}), bearer: token);
        if (c2 != 200 || s == null) continue;
        switch (s['status']) {
          case 'ok':
            return {'ok': true, if (s['data'] != null) 'data': s['data']};
          case 'rejected':
            return {'ok': false, 'reason': s['reason'] ?? 'UNKNOWN'};
          case 'expired':
            return const {'ok': false, 'reason': 'TIMEOUT'};
        }
      }
    } catch (_) {
      return const {'ok': false, 'reason': 'NOT_CONNECTED'};
    }
    return const {'ok': false, 'reason': 'TIMEOUT'};
  }

  Future<CommandResult> _command(WallboxCommand cmd, [Map<String, dynamic>? args]) async {
    final ack = await _request(cmd, args);
    if (ack == null) return const CommandResult.rejected(CommandRejection.notConnected);
    final r = Esp32Codec.ack(ack);
    unawaited(_tick()); // pull the resulting state right away
    return r;
  }

  // Direct calls are REAL-origin by definition (this is the physical service);
  // every command, whatever its entry point, goes through the gate in [execute].
  CommandRequest _real(WallboxCommand c, {String? authId, WallboxConfig? config}) =>
      CommandRequest(c, origin: DataSource.real, authId: authId, config: config);

  @override
  Future<CommandResult> execute(CommandRequest r) async {
    final rejected = PhysicalCommandGate.check(r, path: _gatePath);
    if (rejected != null) return rejected;
    return _command(r.command, switch (r.command) {
      WallboxCommand.startCharging => r.authId == null ? null : {'authId': r.authId},
      WallboxCommand.setConfig => r.config == null ? null : Esp32Codec.configArgs(r.config!),
      _ => null,
    });
  }

  @override
  Future<CommandResult> requestAuthorization() => execute(_real(WallboxCommand.requestAuthorization));
  @override
  Future<CommandResult> cancelAuthorization() => execute(_real(WallboxCommand.cancelAuthorization));
  @override
  Future<CommandResult> startCharging({String? authId}) => execute(_real(WallboxCommand.startCharging, authId: authId));
  @override
  Future<CommandResult> stopCharging() => execute(_real(WallboxCommand.stopCharging));
  @override
  Future<CommandResult> pauseCharging() => execute(_real(WallboxCommand.pauseCharging));
  @override
  Future<CommandResult> resumeCharging() => execute(_real(WallboxCommand.resumeCharging));
  @override
  Future<CommandResult> clearFaults() => execute(_real(WallboxCommand.clearFaults));
  @override
  Future<CommandResult> updateConfig(WallboxConfig config) => execute(_real(WallboxCommand.setConfig, config: config));

  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async {
    final ack = await _request(WallboxCommand.getSessions, {'limit': limit});
    final list = (ack?['data'] as Map?)?['sessions'];
    if (list is! List) return const [];
    final now = DateTime.now();
    return [for (final s in list) if (s is Map<String, dynamic>) Esp32Codec.session(s, receivedAt: now)];
  }

  @override
  Future<ChargingSession?> fetchSession(String sessionId) async {
    final ack = await _request(WallboxCommand.getSession, {'id': sessionId});
    final s = (ack?['data'] as Map?)?['session'];
    return s is Map<String, dynamic> ? Esp32Codec.session(s, receivedAt: DateTime.now()) : null;
  }

  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async {
    final ack = await _request(WallboxCommand.getEvents, {'limit': limit});
    final list = (ack?['data'] as Map?)?['events'];
    if (list is! List) return const [];
    final now = DateTime.now();
    return [for (final e in list) if (e is Map<String, dynamic>) Esp32Codec.event(e, receivedAt: now)];
  }

  @override
  Future<void> disconnect() async {
    _wanted = false;
    _poll?.cancel();
    _setLink(LinkPhase.disconnected);
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await Future.wait([_link.close(), _telemetry.close(), _events.close(), _rfid.close()]);
  }

  /// Pairs the app with a wallbox using the one-time code shown on its display.
  /// Returns (token, deviceId, name) or throws a user-readable [StateError].
  static Future<({String token, String deviceId, String name})> pair(CloudHttp http, Uri baseUrl, String code) async {
    final digits = code.replaceAll(RegExp(r'\D'), '');
    if (digits.length != 8) throw StateError('The pairing code has 8 digits.');
    final url = baseUrl.replace(path: '${baseUrl.path.replaceAll(RegExp(r'/$'), '')}/api/app/pair');
    final (status, j) = await http.request('POST', url, body: {'code': digits});
    if (status == 200 && j?['token'] is String) {
      return (token: j!['token'] as String, deviceId: j['deviceId'] as String? ?? '?', name: j['name'] as String? ?? 'Wallbox');
    }
    if (status == 429) throw StateError('Too many attempts. Wait 10 minutes and try again.');
    throw StateError('Code not accepted. Create a new code on the wallbox and try again.');
  }
}
