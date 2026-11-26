import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../physical/command_gate.dart';
import '../wallbox_service.dart';
import 'esp32_codec.dart';
import 'esp32_transport.dart';

/// Talks to the physical wallbox over local Wi-Fi.
///
/// Responsibilities: keep the link alive (reconnect with backoff), decode
/// frames into typed models, correlate command acks by id. It never makes
/// control decisions — the ESP32 validates and executes every command.
class Esp32WallboxService implements WallboxService, PhysicalCommandPort {
  static const _gatePath = 'ESP32 Wi-Fi';

  Esp32WallboxService({required Esp32Transport Function() transportFactory, this.commandTimeout = const Duration(seconds: 5)})
      : _factory = transportFactory;

  final Esp32Transport Function() _factory;
  final Duration commandTimeout;

  final _linkCtrl = StreamController<LinkState>.broadcast();
  final _telemetryCtrl = StreamController<WallboxTelemetry>.broadcast();
  final _eventsCtrl = StreamController<SystemEvent>.broadcast();
  final _rfidCtrl = StreamController<RfidEvent>.broadcast();

  Esp32Transport? _transport;
  bool _wanted = false;
  int _attempt = 0;
  int _cmdNo = 0;
  final String _idPrefix = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  Completer<void>? _sessionDone;
  String _label = 'Wi-Fi';

  @override
  String get transportLabel => _label;
  @override
  Stream<LinkState> get link => _linkCtrl.stream;
  @override
  Stream<WallboxTelemetry> get telemetry => _telemetryCtrl.stream;
  @override
  Stream<SystemEvent> get events => _eventsCtrl.stream;
  @override
  Stream<RfidEvent> get rfidEvents => _rfidCtrl.stream;

  @override
  Future<void> connect() async {
    if (_wanted) return;
    _wanted = true;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    var everConnected = false;
    while (_wanted) {
      final t = _factory();
      _label = t.label;
      // Only the very first attempt reads as "connecting"; once a live link
      // has dropped, retries are shown as offline (with the retry countdown).
      if (!everConnected) _linkCtrl.add(LinkState(LinkPhase.connecting, transport: _label));
      try {
        await t.open();
        _transport = t;
        _attempt = 0;
        everConnected = true;
        _linkCtrl.add(LinkState(LinkPhase.connected, transport: _label, lastFrameAt: DateTime.now()));
        _sessionDone = Completer<void>();
        final sub = t.frames.listen(_onFrame, onDone: _endSession, onError: (_) {});
        await _sessionDone!.future;
        await sub.cancel();
      } catch (_) {
        // Unreachable / refused / timed out — handled by backoff below.
      }
      _transport = null;
      _failPending();
      // Never let a misbehaving transport stall the reconnect loop.
      await t.close().timeout(const Duration(seconds: 2), onTimeout: () {}).catchError((_) {});
      if (!_wanted) break;
      final wait = Duration(seconds: math.min(15, 1 << math.min(_attempt++, 4)));
      _linkCtrl.add(LinkState(LinkPhase.unreachable, transport: _label, retryIn: wait));
      await Future<void>.delayed(wait);
    }
    _linkCtrl.add(LinkState(LinkPhase.disconnected, transport: _label));
  }

  /// Test builds (--dart-define=E2E_TRACE=true) log every received frame to
  /// logcat so integration runs can be analysed afterwards.
  static const _trace = bool.fromEnvironment('E2E_TRACE');

  void _onFrame(Map<String, dynamic> f) {
    final now = DateTime.now();
    if (_trace) {
      final c = f['charging'];
      debugPrint('[e2e-rx] ${f['type']} seq=${f['seq']} state=${c is Map ? c['state'] : ''} '
          'rfid=${c is Map ? c['rfid'] : ''} result=${f['result'] ?? ''} kind=${(f['event'] as Map?)?['kind'] ?? ''} '
          'id=${f['id'] ?? ''} ok=${f['ok'] ?? ''}');
    }
    try {
      switch (f['type']) {
        case 'telemetry':
          _telemetryCtrl.add(Esp32Codec.telemetry(f, receivedAt: now));
        case 'event':
          if (f['event'] is Map<String, dynamic>) {
            _eventsCtrl.add(Esp32Codec.event(f['event'] as Map<String, dynamic>, receivedAt: now));
          }
        case 'rfid':
          _rfidCtrl.add(Esp32Codec.rfid(f, receivedAt: now));
        case 'ack':
          _pending.remove(f['id'])?.complete(f);
      }
    } catch (_) {
      // A malformed frame must never take the app down.
    }
  }

  void _endSession() {
    final d = _sessionDone;
    if (d != null && !d.isCompleted) d.complete();
  }

  void _failPending() {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(TimeoutException('link lost'));
    }
    _pending.clear();
  }

  Future<Map<String, dynamic>?> _request(WallboxCommand cmd, [Map<String, dynamic>? args]) async {
    final t = _transport;
    if (t == null) return null;
    final id = 'c-$_idPrefix-${++_cmdNo}'; // unique across app restarts (wallbox rejects replays)
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    try {
      await t.send(Esp32Codec.command(id, cmd, args));
      return await c.future.timeout(commandTimeout);
    } catch (_) {
      _pending.remove(id);
      return const {'ok': false, 'reason': 'TIMEOUT'};
    }
  }

  Future<CommandResult> _command(WallboxCommand cmd, [Map<String, dynamic>? args]) async {
    final ack = await _request(cmd, args);
    if (ack == null) return const CommandResult.rejected(CommandRejection.notConnected);
    return Esp32Codec.ack(ack);
  }

  @override
  Future<void> disconnect() async {
    _wanted = false;
    _endSession();
    await _transport?.close();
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
    final list = (ack?['data'] as Map<String, dynamic>?)?['sessions'];
    if (list is! List) return const [];
    final now = DateTime.now();
    return [
      for (final s in list)
        if (s is Map<String, dynamic>) Esp32Codec.session(s, receivedAt: now),
    ];
  }

  @override
  Future<ChargingSession?> fetchSession(String sessionId) async {
    final ack = await _request(WallboxCommand.getSession, {'id': sessionId});
    final s = (ack?['data'] as Map<String, dynamic>?)?['session'];
    return s is Map<String, dynamic> ? Esp32Codec.session(s, receivedAt: DateTime.now()) : null;
  }

  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async {
    final ack = await _request(WallboxCommand.getEvents, {'limit': limit});
    final list = (ack?['data'] as Map<String, dynamic>?)?['events'];
    if (list is! List) return const [];
    final now = DateTime.now();
    return [
      for (final e in list)
        if (e is Map<String, dynamic>) Esp32Codec.event(e, receivedAt: now),
    ];
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await Future.wait([_linkCtrl.close(), _telemetryCtrl.close(), _eventsCtrl.close(), _rfidCtrl.close()]);
  }
}
