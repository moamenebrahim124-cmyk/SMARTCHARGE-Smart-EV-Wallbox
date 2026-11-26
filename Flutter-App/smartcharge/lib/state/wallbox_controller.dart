import 'dart:async';

import 'package:flutter/foundation.dart';

import '../edge_ai/anomaly_status.dart';
import '../models/models.dart';
import '../services/wallbox_service.dart';
import 'app_settings.dart';
import 'measurement_history.dart';

/// In-app alert raised from observed wallbox state transitions.
@immutable
class AppAlert {
  const AppAlert(this.kind, this.severity, this.title, this.message);
  final AlertKind kind;
  final EventSeverity severity;
  final String title;
  final String message;
}

/// Single source of UI state for the wallbox.
///
/// Update granularity (to avoid rebuilding the whole UI at 2 Hz):
/// * [measurements] / [activeSession] – ValueNotifiers, change every frame.
/// * [history]                         – chart data, changes every frame.
/// * the controller itself             – notifies only when discrete state
///   (link, charging state, status flags, faults, events) actually changes.
class WallboxController extends ChangeNotifier {
  WallboxController({required this.history, required this.settings});

  final MeasurementHistory history;
  final AppSettings settings;

  static const staleAfter = Duration(milliseconds: 3500);

  WallboxService? _service;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _watchdog;
  Timer? _bannerTimer;

  LinkState _rawLink = LinkState.initial;
  DateTime? _lastFrame;
  bool _stale = false;
  bool _hasTelemetry = false;
  WallboxStatus _status = WallboxStatus.unknown;
  ChargingStatus _state = ChargingStatus.idle;
  Set<FaultCode> _faults = const {};
  String _signature = '';
  DateTime? _gridRestoredAt;

  final measurements = ValueNotifier<ElectricalMeasurements?>(null);
  final activeSession = ValueNotifier<ChargingSession?>(null);

  /// Latest edge-AI anomaly block from the wallbox telemetry (advisory; null when not reported).
  final anomaly = ValueNotifier<AnomalyStatus?>(null);
  final pendingCommand = ValueNotifier<WallboxCommand?>(null);

  final List<SystemEvent> _events = [];
  List<ChargingSession> _sessions = const [];
  bool _sessionsLoading = false;
  bool _sessionsError = false;

  final _rfidCtrl = StreamController<RfidEvent>.broadcast();
  final _alertCtrl = StreamController<AppAlert>.broadcast();

  // ───────────────────────── Read API ─────────────────────────

  WallboxService? get service => _service;
  SimulationControl? get simulator => _service is SimulationControl ? _service as SimulationControl : null;

  LinkState get link => _stale
      ? LinkState(LinkPhase.stale, transport: _rawLink.transport, lastFrameAt: _lastFrame)
      : _rawLink;

  /// Telemetry is fresh and trustworthy.
  bool get isLive => link.isLive && _hasTelemetry;
  bool get hasTelemetry => _hasTelemetry;
  WallboxStatus get status => _status.copyWith(online: isLive);
  ChargingStatus get chargingStatus => _state;
  Set<FaultCode> get faults => _faults;
  List<SystemEvent> get events => List.unmodifiable(_events);
  List<ChargingSession> get sessions => _sessions;
  bool get sessionsLoading => _sessionsLoading;

  /// The last sessions refresh failed (list keeps the previous data).
  bool get sessionsError => _sessionsError;
  Stream<RfidEvent> get rfidEvents => _rfidCtrl.stream;
  Stream<AppAlert> get alerts => _alertCtrl.stream;

  /// True for a few seconds after the grid comes back.
  bool get showGridRestored =>
      _gridRestoredAt != null && DateTime.now().difference(_gridRestoredAt!) < const Duration(seconds: 8);

  // ───────────────────────── Lifecycle ─────────────────────────

  Future<void> attach(WallboxService service) async {
    await _detach();
    _service = service;
    _subs
      ..add(service.link.listen(_onLink))
      ..add(service.telemetry.listen(_onTelemetry))
      ..add(service.events.listen(_onEvent))
      ..add(service.rfidEvents.listen(_rfidCtrl.add));
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) => _checkStale());
    notifyListeners();
    await service.connect();
    unawaited(refreshSessions());
    unawaited(_loadEvents());
  }

  bool _disposed = false;

  Future<void> _detach() async {
    _watchdog?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final old = _service;
    _service = null;
    if (old != null) await old.dispose();
    if (_disposed) return; // dispose() does not await _detach(); the notifiers are gone
    _rawLink = LinkState.initial;
    _hasTelemetry = false;
    _stale = false;
    _status = WallboxStatus.unknown;
    _state = ChargingStatus.idle;
    _faults = const {};
    _signature = '';
    _events.clear();
    _sessions = const [];
    measurements.value = null;
    activeSession.value = null;
    anomaly.value = null;
    history.clear();
  }

  Future<void> reconnect() async {
    final s = _service;
    if (s == null) return;
    await s.disconnect();
    await s.connect();
  }

  @override
  void dispose() {
    _disposed = true;
    _detach();
    _bannerTimer?.cancel();
    _rfidCtrl.close();
    _alertCtrl.close();
    measurements.dispose();
    activeSession.dispose();
    anomaly.dispose();
    pendingCommand.dispose();
    super.dispose();
  }

  // ───────────────────────── Inbound ─────────────────────────

  void _onLink(LinkState l) {
    _rawLink = l;
    if (l.phase != LinkPhase.connected) _hasTelemetry = false;
    notifyListeners();
  }

  void _checkStale() {
    final last = _lastFrame;
    final stale = _rawLink.phase == LinkPhase.connected &&
        last != null &&
        DateTime.now().difference(last) > staleAfter;
    if (stale != _stale) {
      _stale = stale;
      if (stale) {
        _alert(AlertKind.faults, EventSeverity.warning, 'Connection interrupted',
            'No data from the wallbox. Charging continues under wallbox control.');
      }
      notifyListeners();
    }
  }

  void _onTelemetry(WallboxTelemetry t) {
    _lastFrame = DateTime.now();
    final prevState = _state;
    final prevGrid = _status.gridAvailable;
    final prevFaults = _faults;
    final hadTelemetry = _hasTelemetry;

    _hasTelemetry = true;
    _status = t.status;
    _state = t.chargingStatus;
    _faults = t.faults;

    history.add(t.measurements);
    measurements.value = t.measurements;
    activeSession.value = t.activeSession;
    anomaly.value = t.anomaly;

    if (hadTelemetry) _detectTransitions(prevState, prevGrid, prevFaults);

    // Notify on any discrete change — and always when the link becomes live
    // again: after a reconnect the wallbox state (signature) is often
    // identical to before the drop, and the UI would stay on "Connecting".
    final sig = _signatureOf(t);
    if (sig != _signature || _stale || !hadTelemetry) {
      _signature = sig;
      _stale = false;
      notifyListeners();
    }
  }

  void _detectTransitions(ChargingStatus prev, bool prevGrid, Set<FaultCode> prevFaults) {
    if (prevGrid && !_status.gridAvailable) {
      _gridRestoredAt = null;
      _alert(AlertKind.gridFailure, EventSeverity.critical, 'Grid power lost',
          'Charging stopped. Electronics backup active.');
    } else if (!prevGrid && _status.gridAvailable) {
      _gridRestoredAt = DateTime.now();
      _bannerTimer?.cancel();
      _bannerTimer = Timer(const Duration(seconds: 8), notifyListeners);
      _alert(AlertKind.gridRestored, EventSeverity.success, 'Grid power restored', 'Wallbox ready.');
    }
    if (prev != ChargingStatus.charging && _state == ChargingStatus.charging) {
      _alert(AlertKind.chargingStarted, EventSeverity.success, 'Charging started', 'Energy is flowing to your vehicle.');
    } else if ((prev == ChargingStatus.charging || prev == ChargingStatus.paused) &&
        (_state == ChargingStatus.completed || _state == ChargingStatus.idle)) {
      _alert(AlertKind.chargingStopped, EventSeverity.info, 'Charging stopped', 'The session has ended.');
    }
    final newFaults = _faults.difference(prevFaults);
    if (newFaults.isNotEmpty) {
      // Title names the most serious new fault; the message is fixed text so it
      // can be shown in Arabic (codes are listed on the Charger tab).
      _alert(AlertKind.faults, EventSeverity.critical, faultAlertTitle(newFaults), 'Open Charger for details.');
    }
  }

  String _signatureOf(WallboxTelemetry t) {
    final s = t.status;
    return [
      t.chargingStatus.wire, s.deviceId, s.name, s.gridAvailable, s.backupActive, s.contactorState.wire,
      s.rfidState.wire, s.voltageSensorStatus.wire, s.currentSensorStatus.wire, s.firmwareVersion,
      s.currentLimitA, s.ctModel?.wire, t.faults.map((f) => f.wire).join(','), t.activeSession?.sessionId,
      // Reboot detection and START binding must reach listeners immediately.
      s.bootId, s.authId,
    ].join('|');
  }

  void _onEvent(SystemEvent e) {
    _events.insert(0, e);
    if (_events.length > 100) _events.removeLast();
    if (e.type == SystemEventType.sessionCompleted) unawaited(refreshSessions());
    notifyListeners();
  }

  Future<void> _loadEvents() async {
    final s = _service;
    if (s == null) return;
    final list = await s.fetchEvents();
    final known = _events.map((e) => e.eventId).toSet();
    _events
      ..addAll(list.where((e) => !known.contains(e.eventId)))
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    notifyListeners();
  }

  Future<void> refreshSessions() async {
    final s = _service;
    if (s == null) return;
    _sessionsLoading = true;
    notifyListeners();
    try {
      _sessions = await s.fetchSessions();
      _sessionsError = false;
    } catch (_) {
      _sessionsError = true;
    } finally {
      _sessionsLoading = false;
      notifyListeners();
    }
  }

  void _alert(AlertKind kind, EventSeverity sev, String title, String msg) {
    if (!settings.alertEnabled(kind) || _alertCtrl.isClosed) return;
    _alertCtrl.add(AppAlert(kind, sev, title, msg));
  }

  // ───────────────────────── Commands ─────────────────────────

  /// Origin stamped on every command this controller issues: SIM while the
  /// app is in simulator mode, REAL otherwise. If a physical service were ever
  /// attached in simulator mode, its gate rejects the SIM-origin command.
  DataSource get commandOrigin => settings.connectionMode == ConnectionMode.simulator ? DataSource.sim : DataSource.real;

  Future<CommandResult> _run(CommandRequest r, Future<CommandResult> Function(WallboxService s) f) async {
    final s = _service;
    if (s == null) return const CommandResult.rejected(CommandRejection.notConnected);
    if (link.phase == LinkPhase.stale) return const CommandResult.rejected(CommandRejection.timeout);
    pendingCommand.value = r.command;
    try {
      final port = s is PhysicalCommandPort ? s as PhysicalCommandPort : null;
      return await (port != null ? port.execute(r) : f(s));
    } finally {
      pendingCommand.value = null;
    }
  }

  CommandRequest _req(WallboxCommand c, {String? authId, WallboxConfig? config}) =>
      CommandRequest(c, origin: commandOrigin, authId: authId, config: config);

  Future<CommandResult> requestAuthorization() =>
      _run(_req(WallboxCommand.requestAuthorization), (s) => s.requestAuthorization());
  Future<CommandResult> cancelAuthorization() =>
      _run(_req(WallboxCommand.cancelAuthorization), (s) => s.cancelAuthorization());
  /// START bound to the authorization the caller observed ([authId], from ACCESS_GRANTED).
  Future<CommandResult> startCharging({String? authId}) =>
      _run(_req(WallboxCommand.startCharging, authId: authId), (s) => s.startCharging(authId: authId));
  Future<CommandResult> stopCharging() => _run(_req(WallboxCommand.stopCharging), (s) => s.stopCharging());
  Future<CommandResult> pauseCharging() => _run(_req(WallboxCommand.pauseCharging), (s) => s.pauseCharging());
  Future<CommandResult> resumeCharging() => _run(_req(WallboxCommand.resumeCharging), (s) => s.resumeCharging());
  Future<CommandResult> clearFaults() => _run(_req(WallboxCommand.clearFaults), (s) => s.clearFaults());
  Future<CommandResult> updateConfig(WallboxConfig c) =>
      _run(_req(WallboxCommand.setConfig, config: c), (s) => s.updateConfig(c));
  Future<ChargingSession?> fetchSession(String id) async => _service?.fetchSession(id);
}

/// Notification title for newly raised faults — the most serious one is named
/// (welded contactor first, then contactor, overcurrent, sensor faults).
String faultAlertTitle(Set<FaultCode> faults) {
  if (faults.contains(FaultCode.contactorWelded)) return 'Possible welded contactor';
  if (faults.contains(FaultCode.contactor)) return 'Contactor not responding';
  if (faults.contains(FaultCode.overcurrent)) return 'Current limit exceeded';
  if (faults.contains(FaultCode.voltageSensor)) return 'Voltage sensor fault';
  if (faults.contains(FaultCode.currentSensor)) return 'Current sensor fault';
  if (faults.contains(FaultCode.invalidMeasurement)) return 'Measurements look wrong';
  return 'Wallbox needs attention';
}
