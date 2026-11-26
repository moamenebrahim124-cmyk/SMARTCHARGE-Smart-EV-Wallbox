import 'dart:async';
import 'dart:math' as math;

import '../../core/constants/brand.dart';
import '../../models/models.dart';
import '../wallbox_service.dart';
import 'electrical_model.dart';
import 'session_recorder.dart';
import 'session_seed.dart';

/// Simulated wallbox that behaves like the ESP32 firmware is expected to:
/// it owns the state machine, validates commands, drives a (virtual)
/// contactor and reports physically consistent measurements.
class MockWallboxService implements WallboxService, SimulationControl {
  MockWallboxService({
    this.startWithActiveSession = true,
    math.Random? random,
    this.tick = const Duration(milliseconds: 500),
  })  : _rng = random ?? math.Random(),
        _model = ElectricalModel(random: random);

  final bool startWithActiveSession;
  final Duration tick;
  final math.Random _rng;
  final ElectricalModel _model;

  static const _deviceId = 'WB-001';
  static const _firmware = '0.9.4-proto';
  static const _validCardUser = 'Owner';
  static const _validCardUid = '•• 4F:2A';

  final _linkCtrl = StreamController<LinkState>.broadcast();
  final _telemetryCtrl = StreamController<WallboxTelemetry>.broadcast();
  final _eventsCtrl = StreamController<SystemEvent>.broadcast();
  final _rfidCtrl = StreamController<RfidEvent>.broadcast();

  Timer? _timer;
  Timer? _authTimeout;
  DateTime _lastTick = DateTime.now();
  final DateTime _boot = DateTime.now().subtract(const Duration(hours: 26, minutes: 13));

  bool _connected = false;
  DateTime? _linkDroppedUntil;

  ChargingStatus _state = ChargingStatus.idle;
  bool _contactorClosed = false;
  bool _backupActive = false;
  RfidState _rfid = RfidState.ready;
  final Set<FaultCode> _faults = {};
  SessionRecorder? _session;
  String? _authorizedUser;
  VehicleLoad _load = VehicleLoad.normal;

  double _limitA = HardwareSpec.defaultCurrentLimitA;
  double _autoStopWh = 0;
  CtModel _ct = CtModel.fitted;
  String _name = 'Garage Wallbox';

  Duration _lowCurrentFor = Duration.zero;
  Duration _overcurrentFor = Duration.zero;

  late final List<ChargingSession> _history = SessionSeed.history(DateTime.now());
  final List<SystemEvent> _eventLog = [];
  int _seq = 0;
  int _eventNo = 0;

  // ───────────────────────── WallboxService ─────────────────────────

  @override
  String get transportLabel => 'Simulator';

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
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    _connected = true;
    if (startWithActiveSession && _session == null && _history.isNotEmpty) _seedActiveSession();
    _lastTick = DateTime.now();
    _timer = Timer.periodic(tick, (_) => _onTick());
    _linkCtrl.add(LinkState(LinkPhase.connected, transport: transportLabel, lastFrameAt: DateTime.now()));
    _log(SystemEventType.linkRestored, EventSeverity.info, 'Connected to $_name.');
    _onTick();
  }

  @override
  Future<void> disconnect() async {
    _timer?.cancel();
    _timer = null;
    _connected = false;
    _linkCtrl.add(LinkState(LinkPhase.disconnected, transport: transportLabel));
  }

  @override
  Future<CommandResult> requestAuthorization() => _exec(() {
        if (!_model.gridAvailable) return const CommandResult.rejected(CommandRejection.gridUnavailable);
        if (_blockingFaults.isNotEmpty) return const CommandResult.rejected(CommandRejection.activeFault);
        switch (_state) {
          case ChargingStatus.idle || ChargingStatus.completed || ChargingStatus.authenticationRequired:
            _state = ChargingStatus.authenticationRequired;
            _rfid = _faults.contains(FaultCode.rfidReader) ? RfidState.error : RfidState.ready;
            _armAuthTimeout();
            return const CommandResult.ok();
          case ChargingStatus.ready:
            return const CommandResult.ok();
          default:
            return const CommandResult.rejected(CommandRejection.invalidState);
        }
      });

  @override
  Future<CommandResult> cancelAuthorization() => _exec(() {
        if (_state == ChargingStatus.authenticationRequired ||
            _state == ChargingStatus.ready ||
            _state == ChargingStatus.authenticating) {
          _toIdle();
          return const CommandResult.ok();
        }
        return const CommandResult.rejected(CommandRejection.invalidState);
      });

  @override
  Future<CommandResult> startCharging({String? authId}) => _exec(() {
        final pre = _preconditions();
        if (pre != null) return CommandResult.rejected(pre);
        if (_state == ChargingStatus.paused) return _resume();
        if (_state != ChargingStatus.ready) {
          return const CommandResult.rejected(CommandRejection.notAuthorized);
        }
        _authTimeout?.cancel();
        final now = DateTime.now();
        _session = SessionRecorder(
          sessionId: 'S-${(2401 + _history.length).toString().padLeft(5, '0')}',
          startTime: now,
          authenticationMethod: AuthenticationMethod.rfid,
          userLabel: _authorizedUser,
        );
        _model.resetEnergy();
        _contactorClosed = true;
        _state = ChargingStatus.charging;
        _log(SystemEventType.chargingStarted, EventSeverity.success, 'Charging started.');
        return const CommandResult.ok();
      }, latency: const Duration(milliseconds: 900));

  @override
  Future<CommandResult> stopCharging() => _exec(() {
        if (_state != ChargingStatus.charging && _state != ChargingStatus.paused) {
          return const CommandResult.rejected(CommandRejection.invalidState);
        }
        _endSession(SessionFinalStatus.stoppedByUser, ChargingStatus.completed);
        _log(SystemEventType.chargingStopped, EventSeverity.info, 'Charging stopped from the app.');
        return const CommandResult.ok();
      });

  @override
  Future<CommandResult> pauseCharging() => _exec(() {
        if (_state != ChargingStatus.charging) return const CommandResult.rejected(CommandRejection.invalidState);
        _contactorClosed = false;
        _state = ChargingStatus.paused;
        _log(SystemEventType.chargingPaused, EventSeverity.info, 'Charging paused. Session remains open.');
        return const CommandResult.ok();
      });

  @override
  Future<CommandResult> resumeCharging() => _exec(() {
        final pre = _preconditions();
        if (pre != null) return CommandResult.rejected(pre);
        if (_state != ChargingStatus.paused) return const CommandResult.rejected(CommandRejection.invalidState);
        return _resume();
      });

  @override
  Future<CommandResult> clearFaults() => _exec(() {
        // Only latched faults whose cause is gone can be reset.
        _faults.removeWhere((f) => f == FaultCode.overcurrent || f == FaultCode.invalidMeasurement);
        if (_state == ChargingStatus.fault && _blockingFaults.isEmpty) _toIdle();
        return _blockingFaults.isEmpty
            ? const CommandResult.ok()
            : const CommandResult.rejected(CommandRejection.activeFault);
      });

  @override
  Future<CommandResult> updateConfig(WallboxConfig config) => _exec(() {
        if (config.currentLimitA != null) {
          _limitA = config.currentLimitA!.clamp(HardwareSpec.minCurrentLimitA, HardwareSpec.maxCurrentLimitA);
        }
        if (config.autoStopEnergyWh != null) _autoStopWh = math.max(0, config.autoStopEnergyWh!);
        if (config.ctModelWire != null) _ct = CtModel.fromWire(config.ctModelWire);
        if (config.name != null && config.name!.trim().isNotEmpty) _name = config.name!.trim();
        _log(SystemEventType.configChanged, EventSeverity.info, 'Wallbox configuration updated.');
        return const CommandResult.ok();
      });

  @override
  Future<List<ChargingSession>> fetchSessions({int limit = 50}) async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    return _history.take(limit).toList();
  }

  @override
  Future<ChargingSession?> fetchSession(String sessionId) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (_session?.sessionId == sessionId) return _session!.snapshot(now: DateTime.now());
    for (final s in _history) {
      if (s.sessionId == sessionId) return s;
    }
    return null;
  }

  @override
  Future<List<SystemEvent>> fetchEvents({int limit = 50}) async =>
      _eventLog.reversed.take(limit).toList();

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    _authTimeout?.cancel();
    await Future.wait([_linkCtrl.close(), _telemetryCtrl.close(), _eventsCtrl.close(), _rfidCtrl.close()]);
  }

  // ───────────────────────── SimulationControl ─────────────────────────

  @override
  VehicleLoad get vehicleLoad => _load;

  @override
  void setVehicleLoad(VehicleLoad load) => _load = load;

  @override
  void cutGrid() {
    if (!_model.gridAvailable) return;
    _model.gridAvailable = false;
    // The contactor coil is fed from the grid: it drops out physically.
    if (_session != null) {
      _endSession(SessionFinalStatus.gridLoss, ChargingStatus.gridOff);
    }
    _contactorClosed = false;
    _authTimeout?.cancel();
    _authorizedUser = null;
    _rfid = RfidState.ready;
    _state = ChargingStatus.gridOff;
    _backupActive = true;
    _log(SystemEventType.gridLost, EventSeverity.critical, 'Household grid power lost. EV charging stopped.');
    _log(SystemEventType.info, EventSeverity.warning, 'Electronics backup active. EV outlet de-energized.');
  }

  @override
  void restoreGrid() {
    if (_model.gridAvailable) return;
    _model.gridAvailable = true;
    // Give the supply a moment to settle before leaving backup.
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      if (!_model.gridAvailable) return;
      _backupActive = false;
      _state = _blockingFaults.isEmpty ? ChargingStatus.idle : ChargingStatus.fault;
      _log(SystemEventType.gridRestored, EventSeverity.success,
          'Grid power restored. Wallbox ready — charging does not resume automatically.');
    });
  }

  @override
  void injectFault(FaultCode fault) {
    if (_faults.contains(fault)) return;
    _faults.add(fault);
    switch (fault) {
      case FaultCode.voltageSensor:
        _model.voltageSensorOk = false;
      case FaultCode.currentSensor:
        _model.currentSensorOk = false;
      case FaultCode.rfidReader:
        _rfid = RfidState.error;
      default:
        break;
    }
    _log(SystemEventType.faultRaised, EventSeverity.critical, _faultLogText(fault));
    if (_blockingFaults.isNotEmpty) _tripOnFault();
  }

  @override
  void clearInjectedFaults() {
    _faults.clear();
    _model
      ..voltageSensorOk = true
      ..currentSensorOk = true;
    if (_rfid == RfidState.error) _rfid = RfidState.ready;
    if (_state == ChargingStatus.fault) _toIdle();
    _log(SystemEventType.faultCleared, EventSeverity.success, 'All faults cleared.');
  }

  @override
  void dropLink(Duration duration) => _linkDroppedUntil = DateTime.now().add(duration);

  @override
  void presentCard({required bool valid}) {
    if (!_connected || !_model.gridAvailable) return;
    if (_faults.contains(FaultCode.rfidReader)) {
      _rfidCtrl.add(RfidEvent(result: RfidResult.readerError, timestamp: DateTime.now()));
      return;
    }
    const allowed = {ChargingStatus.idle, ChargingStatus.authenticationRequired, ChargingStatus.completed};
    if (!allowed.contains(_state)) return;
    _state = ChargingStatus.authenticating;
    _rfid = RfidState.ready;
    Future<void>.delayed(const Duration(milliseconds: 1300), () {
      if (_state != ChargingStatus.authenticating) return;
      final now = DateTime.now();
      if (valid) {
        _rfid = RfidState.authenticated;
        _authorizedUser = _validCardUser;
        _state = ChargingStatus.ready;
        _armAuthTimeout();
        _rfidCtrl.add(RfidEvent(result: RfidResult.accepted, timestamp: now, userLabel: _validCardUser, maskedUid: _validCardUid));
        _log(SystemEventType.rfidAccepted, EventSeverity.success, 'Card verified ($_validCardUser).');
      } else {
        _rfid = RfidState.denied;
        _state = ChargingStatus.authenticationRequired;
        _rfidCtrl.add(RfidEvent(result: RfidResult.denied, timestamp: now, maskedUid: '•• 91:C3'));
        _log(SystemEventType.rfidDenied, EventSeverity.warning, 'Unrecognised card presented.');
        Future<void>.delayed(const Duration(seconds: 4), () {
          if (_rfid == RfidState.denied) _rfid = RfidState.ready;
        });
      }
    });
  }

  // ───────────────────────── Internals ─────────────────────────

  Set<FaultCode> get _blockingFaults => _faults.where((f) => f != FaultCode.rfidReader).toSet();

  CommandRejection? _preconditions() {
    if (!_model.gridAvailable) return CommandRejection.gridUnavailable;
    if (!_model.voltageSensorOk || !_model.currentSensorOk) return CommandRejection.sensorFault;
    if (_blockingFaults.isNotEmpty) return CommandRejection.activeFault;
    return null;
  }

  CommandResult _resume() {
    _contactorClosed = true;
    _state = ChargingStatus.charging;
    _log(SystemEventType.chargingStarted, EventSeverity.success, 'Charging resumed.');
    return const CommandResult.ok();
  }

  Future<CommandResult> _exec(CommandResult Function() action, {Duration latency = const Duration(milliseconds: 350)}) async {
    if (!_connected) return const CommandResult.rejected(CommandRejection.notConnected);
    if (_linkDown) {
      await Future<void>.delayed(const Duration(seconds: 4));
      return const CommandResult.rejected(CommandRejection.timeout);
    }
    await Future<void>.delayed(latency + Duration(milliseconds: _rng.nextInt(150)));
    final r = action();
    _emit(DateTime.now(), _lastMeasurement);
    return r;
  }

  bool get _linkDown => _linkDroppedUntil != null && DateTime.now().isBefore(_linkDroppedUntil!);

  void _armAuthTimeout() {
    _authTimeout?.cancel();
    _authTimeout = Timer(const Duration(seconds: 90), () {
      if (_state == ChargingStatus.authenticationRequired || _state == ChargingStatus.ready) {
        _toIdle();
        _log(SystemEventType.info, EventSeverity.info, 'Authorization expired. Tap your card again to charge.');
      }
    });
  }

  void _toIdle() {
    _authTimeout?.cancel();
    _authorizedUser = null;
    _contactorClosed = false;
    if (_rfid != RfidState.error) _rfid = RfidState.ready;
    _state = ChargingStatus.idle;
  }

  void _endSession(SessionFinalStatus status, ChargingStatus next) {
    _contactorClosed = false;
    final rec = _session;
    _session = null;
    if (rec != null) {
      final s = rec.snapshot(now: DateTime.now(), status: status, endTime: DateTime.now());
      _history.insert(0, s);
      _log(SystemEventType.sessionCompleted, EventSeverity.info,
          'Session ${s.sessionId} ended · ${(s.energyWh / 1000).toStringAsFixed(2)} kWh delivered.');
    }
    _authorizedUser = null;
    if (_rfid != RfidState.error) _rfid = RfidState.ready;
    _state = next;
  }

  void _tripOnFault() {
    if (_session != null) {
      _endSession(SessionFinalStatus.fault, ChargingStatus.fault);
    } else {
      _contactorClosed = false;
      _authTimeout?.cancel();
      _authorizedUser = null;
      if (_model.gridAvailable) _state = ChargingStatus.fault;
    }
  }

  void _seedActiveSession() {
    final now = DateTime.now();
    final start = now.subtract(const Duration(minutes: 38, seconds: 12));
    final seeded = SessionSeed.build(
      id: 'S-${(2401 + _history.length).toString().padLeft(5, '0')}',
      start: start,
      duration: now.difference(start),
      amps: 16,
      status: SessionFinalStatus.active,
      rng: math.Random(11),
      step: const Duration(seconds: 15),
    );
    _session = SessionRecorder(
      sessionId: seeded.sessionId,
      startTime: start,
      authenticationMethod: AuthenticationMethod.rfid,
      userLabel: _validCardUser,
    )..seed(
        energyWh: seeded.energyWh,
        samples: seeded.powerProfile,
        avgV: seeded.averageVoltage ?? 230,
        avgI: seeded.averageCurrent ?? 16,
        avgPf: seeded.averagePowerFactor ?? 0.99,
      );
    _model
      ..resetEnergy(seeded.energyWh)
      ..primeCurrent(_demandA);
    _authorizedUser = _validCardUser;
    _rfid = RfidState.authenticated;
    _contactorClosed = true;
    _state = ChargingStatus.charging;
  }

  double get _demandA => switch (_load) {
        VehicleLoad.idle => 0,
        VehicleLoad.normal => 16,
        VehicleLoad.high => _limitA * 0.96,
      };

  ElectricalMeasurements? _lastMeasurement;

  void _onTick() {
    final now = DateTime.now();
    var dt = now.difference(_lastTick);
    if (dt > const Duration(seconds: 2)) dt = const Duration(seconds: 2);
    _lastTick = now;

    final m = _model.step(dt: dt, now: now, contactorClosed: _contactorClosed, demandA: _demandA);
    _lastMeasurement = m;
    _session?.add(m, energized: _contactorClosed);
    _supervise(m, dt);
    _emit(now, m);
  }

  /// What the firmware's supervision loop would do.
  void _supervise(ElectricalMeasurements m, Duration dt) {
    if (_state != ChargingStatus.charging) {
      _lowCurrentFor = Duration.zero;
      _overcurrentFor = Duration.zero;
      return;
    }
    final i = m.current ?? 0;

    // Software overcurrent cutoff (not a certified protective device).
    _overcurrentFor = i > _limitA + 0.5 ? _overcurrentFor + dt : Duration.zero;
    if (_overcurrentFor > const Duration(seconds: 2)) {
      _faults.add(FaultCode.overcurrent);
      _log(SystemEventType.faultRaised, EventSeverity.critical,
          'Current exceeded the ${_limitA.toStringAsFixed(0)} A limit. Charging stopped.');
      _tripOnFault();
      return;
    }

    // Vehicle stopped drawing current → session complete.
    _lowCurrentFor = i < 0.5 ? _lowCurrentFor + dt : Duration.zero;
    if (_lowCurrentFor > const Duration(seconds: 20)) {
      _endSession(SessionFinalStatus.completed, ChargingStatus.completed);
      _log(SystemEventType.chargingStopped, EventSeverity.success, 'Vehicle finished charging.');
      return;
    }

    if (_autoStopWh > 0 && (_session?.energyWh ?? 0) >= _autoStopWh) {
      _endSession(SessionFinalStatus.autoStopped, ChargingStatus.completed);
      _log(SystemEventType.chargingStopped, EventSeverity.success, 'Energy target reached. Charging stopped.');
    }
  }

  void _emit(DateTime now, ElectricalMeasurements? m) {
    if (!_connected || _linkDown || _telemetryCtrl.isClosed) return;
    final status = WallboxStatus(
      deviceId: _deviceId,
      name: _name,
      online: true,
      gridAvailable: _model.gridAvailable,
      charging: _state == ChargingStatus.charging && _contactorClosed,
      contactorState: _faults.contains(FaultCode.contactor)
          ? ContactorState.fault
          : (_contactorClosed ? ContactorState.closed : ContactorState.open),
      rfidState: _rfid,
      backupActive: _backupActive,
      voltageSensorStatus: _model.voltageSensorOk ? SensorStatus.ok : SensorStatus.error,
      currentSensorStatus: _model.currentSensorOk ? SensorStatus.ok : SensorStatus.error,
      firmwareVersion: _firmware,
      wifiRssi: -56 - _rng.nextInt(6),
      uptime: now.difference(_boot),
      currentLimitA: _limitA,
      ctModel: _ct,
      measurementSource: 'SIMULATED',
      autoStopWh: _autoStopWh,
    );
    _telemetryCtrl.add(WallboxTelemetry(
      status: status,
      chargingStatus: _state,
      measurements: m ?? ElectricalMeasurements.empty(now),
      activeSession: _session?.snapshot(now: now),
      faults: Set.unmodifiable(_faults),
      sequence: ++_seq,
    ));
  }

  void _log(SystemEventType type, EventSeverity severity, String message) {
    final e = SystemEvent(
      eventId: 'E-${++_eventNo}',
      timestamp: DateTime.now(),
      type: type,
      severity: severity,
      message: message,
    );
    _eventLog.add(e);
    if (_eventLog.length > 200) _eventLog.removeAt(0);
    if (!_eventsCtrl.isClosed) _eventsCtrl.add(e);
  }

  static String _faultLogText(FaultCode f) => switch (f) {
        FaultCode.voltageSensor => 'Voltage sensing unavailable (ZMPT101B channel).',
        FaultCode.currentSensor => 'Current sensing unavailable (SCT-013 channel).',
        FaultCode.contactor => 'Contactor feedback mismatch.',
        FaultCode.rfidReader => 'RFID reader not responding.',
        FaultCode.overcurrent => 'Overcurrent cutoff triggered.',
        FaultCode.invalidMeasurement => 'Measurements out of plausible range.',
        FaultCode.voltageOutOfRange => 'Grid voltage outside the operating window.',
        FaultCode.frequencyOutOfRange => 'Grid frequency outside the operating window.',
        FaultCode.contactorWelded => 'Current while the contactor is open (possible welded contactor).',
      };
}
