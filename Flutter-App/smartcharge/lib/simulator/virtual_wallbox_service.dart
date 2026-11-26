import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../services/wallbox_service.dart';
import 'sim_config.dart';
import 'sim_event.dart';
import 'virtual_wallbox.dart';

/// What the Simulator screen may do. Everything here acts on the virtual
/// wallbox only; commands are stamped with origin SIM.
abstract interface class VirtualWallboxControl implements Listenable, SimulationControl {
  SimSnapshot get snapshot;
  SimConfig get config;
  List<SimEvent> get simEvents;
  SimSessionSummary? summary();
  SimPreset? get preset;

  void setSpeed(int speed);
  void applyPreset(SimPreset preset);

  /// Run a custom scenario: reset with [config], set [speed], start a session.
  CommandResult runScenario(SimConfig config, {int speed = 60});
  void reset();
  Future<CommandResult> command(WallboxCommand command);
  CommandResult quickStart();
  void setChargerSetting(double amps);
  void setVoltageOverride(double? volts);
  void setNoise({double? noisePct, double? driftPctPerHour});
  void loseLink(Duration simDuration);
  void staleTelemetry(Duration simDuration);
  void restoreLink();
  void houseSpike(double amps, Duration simDuration);

  /// House-load source (Run 4): e.g. UCI household (Paris) vs Egypt model.
  void setHouseProfile(HouseProfile profile);

  /// Run 5 demo: while [external] is true the wall-clock timer no longer
  /// advances the engine; [advanceExternal] does (deterministic demo timeline).
  void setExternalClock(bool external);
  void advanceExternal(Duration real);
  void triggerAbnormal(SimAbnormal a);
  void presentVirtualCard({required bool valid});
}

/// [WallboxService] backed by the [VirtualWallbox]. Used in simulator mode
/// instead of a physical service. It is not a [PhysicalCommandPort] and has
/// no path to one.
class VirtualWallboxService extends ChangeNotifier implements WallboxService, SimulationControl, VirtualWallboxControl {
  VirtualWallboxService({SimConfig config = const SimConfig(), DateTime? day, this.tick = const Duration(milliseconds: 250)})
      : _engine = VirtualWallbox(config: config, day: day ?? DateTime.now());

  final VirtualWallbox _engine;
  final Duration tick;

  final _linkCtrl = StreamController<LinkState>.broadcast();
  final _telemetryCtrl = StreamController<WallboxTelemetry>.broadcast();
  final _eventsCtrl = StreamController<SystemEvent>.broadcast();
  final _rfidCtrl = StreamController<RfidEvent>.broadcast();

  Timer? _timer;
  DateTime _last = DateTime.now();
  bool _connected = false;
  int _seq = 0;
  int _emittedEvents = 0;
  int _ticks = 0;
  SimLinkMode _linkShown = SimLinkMode.online;
  VehicleLoad _load = VehicleLoad.normal;
  SimPreset? _preset;

  /// Read-only engine access for tests.
  @visibleForTesting
  VirtualWallbox get engine => _engine;

  // ───────────── WallboxService ─────────────

  @override
  String get transportLabel => 'Virtual wallbox (simulation)';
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
    if (_connected) return;
    _linkCtrl.add(LinkState(LinkPhase.connecting, transport: transportLabel));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _connected = true;
    _last = DateTime.now();
    _timer = Timer.periodic(tick, (_) => _onTick());
    _linkCtrl.add(LinkState(LinkPhase.connected, transport: transportLabel, lastFrameAt: DateTime.now()));
    _emit();
  }

  @override
  Future<void> disconnect() async {
    _timer?.cancel();
    _timer = null;
    _connected = false;
    if (!_linkCtrl.isClosed) _linkCtrl.add(LinkState(LinkPhase.disconnected, transport: transportLabel));
  }

  bool _externalClock = false;

  @override
  void setExternalClock(bool external) => _externalClock = external;

  @override
  void advanceExternal(Duration real) {
    _engine.advance(real);
    _afterChange(emitFrame: ++_ticks % 2 == 0);
  }

  /// Test helper: same as one external clock step.
  @visibleForTesting
  void advanceForTest(Duration real) => advanceExternal(real);

  void _onTick() {
    final now = DateTime.now();
    var dt = now.difference(_last);
    if (dt > const Duration(seconds: 2)) dt = const Duration(seconds: 2); // app was suspended
    _last = now;
    if (_externalClock) return; // the demo drives the clock
    _engine.advance(dt);
    _afterChange(emitFrame: ++_ticks % 2 == 0); // frames at ~2 Hz like the ESP32
  }

  /// Push link changes, new events and (optionally) a frame; notify the screen.
  void _afterChange({bool emitFrame = true}) {
    final mode = _engine.linkMode;
    if (mode != _linkShown && _connected && !_linkCtrl.isClosed) {
      _linkShown = mode;
      // Stale = link up but no frames: the controller detects it by itself.
      if (mode == SimLinkMode.lost) {
        _linkCtrl.add(LinkState(LinkPhase.unreachable, transport: transportLabel, retryIn: const Duration(seconds: 2)));
      } else if (mode == SimLinkMode.online) {
        _linkCtrl.add(LinkState(LinkPhase.connected, transport: transportLabel, lastFrameAt: DateTime.now()));
      }
    }
    _forwardEvents();
    if (emitFrame) _emit();
    notifyListeners();
  }

  void _emit() {
    if (!_connected || _engine.linkMode != SimLinkMode.online || _telemetryCtrl.isClosed) return;
    _telemetryCtrl.add(_engine.frame(++_seq));
  }

  void _forwardEvents() {
    final all = _engine.events;
    if (_emittedEvents > all.length) _emittedEvents = 0; // after reset
    for (final e in all.skip(_emittedEvents)) {
      if (_eventsCtrl.isClosed) break;
      _eventsCtrl.add(_toSystemEvent(e, _emittedEvents + 1));
      _emittedEvents++;
    }
  }

  static SystemEvent _toSystemEvent(SimEvent e, int n) => SystemEvent(
        eventId: 'SIM-E$n',
        timestamp: DateTime.now(),
        type: switch (e.kind) {
          SimEventKind.sessionStarted || SimEventKind.resumed => SystemEventType.chargingStarted,
          SimEventKind.pausedByLoadManager || SimEventKind.pausedByUser || SimEventKind.pausedByUndervoltage =>
            SystemEventType.chargingPaused,
          SimEventKind.sessionEnded => SystemEventType.sessionCompleted,
          SimEventKind.faultRaised => SystemEventType.faultRaised,
          SimEventKind.faultCleared => SystemEventType.faultCleared,
          SimEventKind.linkLost => SystemEventType.linkLost,
          SimEventKind.linkRestored => SystemEventType.linkRestored,
          SimEventKind.chargerSettingChanged => SystemEventType.configChanged,
          _ => SystemEventType.info,
        },
        severity: switch (e.kind) {
          SimEventKind.faultRaised => EventSeverity.critical,
          SimEventKind.pausedByLoadManager || SimEventKind.linkLost || SimEventKind.commandRejected => EventSeverity.warning,
          SimEventKind.sessionStarted || SimEventKind.faultCleared || SimEventKind.resumed => EventSeverity.success,
          _ => EventSeverity.info,
        },
        message: '[SIM] ${e.message}',
      );

  Future<CommandResult> _exec(CommandRequest r) async {
    if (!_connected) return const CommandResult.rejected(CommandRejection.notConnected);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final res = _engine.handle(r);
    _afterChange();
    return res;
  }

  CommandRequest _sim(WallboxCommand c, {String? authId, WallboxConfig? config}) =>
      CommandRequest(c, origin: DataSource.sim, authId: authId, config: config);

  @override
  Future<CommandResult> requestAuthorization() => _exec(_sim(WallboxCommand.requestAuthorization));
  @override
  Future<CommandResult> cancelAuthorization() => _exec(_sim(WallboxCommand.cancelAuthorization));
  @override
  Future<CommandResult> startCharging({String? authId}) => _exec(_sim(WallboxCommand.startCharging, authId: authId));
  @override
  Future<CommandResult> stopCharging() => _exec(_sim(WallboxCommand.stopCharging));
  @override
  Future<CommandResult> pauseCharging() => _exec(_sim(WallboxCommand.pauseCharging));
  @override
  Future<CommandResult> resumeCharging() => _exec(_sim(WallboxCommand.resumeCharging));
  @override
  Future<CommandResult> clearFaults() => _exec(_sim(WallboxCommand.clearFaults));
  @override
  Future<CommandResult> updateConfig(WallboxConfig config) => _exec(_sim(WallboxCommand.setConfig, config: config));

  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async => _engine.history.take(limit).toList();

  @override
  Future<ChargingSession?> fetchSession(String sessionId) async {
    final a = _engine.activeSession;
    if (a?.sessionId == sessionId) return a;
    for (final s in _engine.history) {
      if (s.sessionId == sessionId) return s;
    }
    return null;
  }

  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async => const [];

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    _connected = false;
    await Future.wait([_linkCtrl.close(), _telemetryCtrl.close(), _eventsCtrl.close(), _rfidCtrl.close()]);
    super.dispose();
  }

  // ───────────── SimulationControl (existing developer controls) ─────────────

  @override
  VehicleLoad get vehicleLoad => _load;
  @override
  void setVehicleLoad(VehicleLoad load) {
    _load = load;
    _engine.setChargerSetting(load == VehicleLoad.high ? 20 : 16);
    _afterChange();
  }

  @override
  void cutGrid() => _do(_engine.cutGrid);
  @override
  void restoreGrid() => _do(_engine.restoreGrid);
  @override
  void injectFault(FaultCode fault) => _do(() => _engine.injectFault(fault));
  @override
  void clearInjectedFaults() => _do(_engine.clearInjectedFaults);
  @override
  void dropLink(Duration duration) => _do(() => _engine.loseLink(duration * _engine.speed));
  @override
  void presentCard({required bool valid}) => presentVirtualCard(valid: valid);

  // ───────────── VirtualWallboxControl ─────────────

  void _do(void Function() f) {
    f();
    _afterChange();
  }

  @override
  SimSnapshot get snapshot => _engine.snapshot;
  @override
  SimConfig get config => _engine.config;
  @override
  List<SimEvent> get simEvents => _engine.events;
  @override
  SimSessionSummary? summary() => _engine.summary();
  @override
  SimPreset? get preset => _preset;

  @override
  void setSpeed(int speed) => _do(() => _engine.setSpeed(speed));

  @override
  void applyPreset(SimPreset preset) {
    _preset = preset;
    _engine
      ..reset(preset.config)
      ..setSpeed(60)
      ..quickStart();
    _emittedEvents = 0;
    _afterChange();
  }

  @override
  CommandResult runScenario(SimConfig config, {int speed = 60}) {
    _preset = null;
    _engine
      ..reset(config)
      ..setSpeed(speed);
    final r = _engine.quickStart();
    _emittedEvents = 0;
    _afterChange();
    return r;
  }

  @override
  void setHouseProfile(HouseProfile profile) => _do(() => _engine.setHouseProfile(profile));

  @override
  void reset() {
    _preset = null;
    _engine.reset(const SimConfig());
    _emittedEvents = 0;
    _afterChange();
  }

  @override
  Future<CommandResult> command(WallboxCommand c) =>
      _exec(_sim(c, authId: c == WallboxCommand.startCharging ? _engine.authId : null));

  @override
  CommandResult quickStart() {
    final r = _engine.quickStart();
    _afterChange();
    return r;
  }

  @override
  void setChargerSetting(double amps) => _do(() => _engine.setChargerSetting(amps));
  @override
  void setVoltageOverride(double? volts) => _do(() => _engine.setVoltageOverride(volts));
  @override
  void setNoise({double? noisePct, double? driftPctPerHour}) =>
      _do(() => _engine.setNoise(noisePct: noisePct, driftPctPerHour: driftPctPerHour));
  @override
  void loseLink(Duration simDuration) => _do(() => _engine.loseLink(simDuration));
  @override
  void staleTelemetry(Duration simDuration) => _do(() => _engine.staleTelemetry(simDuration));
  @override
  void restoreLink() => _do(_engine.restoreLink);
  @override
  void houseSpike(double amps, Duration simDuration) => _do(() => _engine.houseSpike(amps, simDuration));
  @override
  void triggerAbnormal(SimAbnormal a) => _do(() => _engine.triggerAbnormal(a));
  @override
  void presentVirtualCard({required bool valid}) {
    _engine.presentCard(valid: valid);
    _afterChange();
    // Mirror the reader result to the RFID stream once the check completes.
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (_rfidCtrl.isClosed) return;
      final ok = _engine.state == ChargingStatus.ready;
      _rfidCtrl.add(RfidEvent(
        result: ok ? RfidResult.accepted : RfidResult.denied,
        timestamp: DateTime.now(),
        userLabel: ok ? 'Owner' : null,
        maskedUid: ok ? '•• SIM:01' : '•• SIM:99',
      ));
    });
  }
}
