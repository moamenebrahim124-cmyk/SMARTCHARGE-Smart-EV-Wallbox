// Virtual wallbox — deterministic engine behind the in-app Simulator.
//
// * Own sim clock: [advance] takes REAL elapsed time and multiplies it by the
//   time-acceleration factor (1×, 10×, 60×); physics is integrated in fixed
//   250 ms windows (the firmware's measurement window), so results do not
//   depend on the UI tick rate or the speed.
// * Mirrors the firmware state machine (WallboxController.cpp): same states,
//   same preconditions, same supervision (overvoltage, undervoltage pause —
//   domain/undervoltage_policy.dart, Run 6 —, overcurrent, no-load completion)
//   and the same house load manager (domain/load_manager.dart). Comm loss
//   (Run 6): the session continues locally, remote START / resume / config
//   are refused (OFFLINE), the virtual card still stops the session. A remote
//   STOP is always accepted (Run 7: it only moves the box to a safe state).
// * Every frame it produces is SIMULATED; every command it accepts must have
//   origin SIM. It has no path to any physical service (see sim_config.dart).

import 'dart:math' as math;

import '../domain/charging_math.dart';
import '../domain/load_manager.dart';
import '../domain/undervoltage_policy.dart';
import '../models/models.dart';
import '../models/tariff.dart';
import '../services/mock/session_recorder.dart';
import 'sim_config.dart';
import 'sim_event.dart';

enum SimLinkMode { online, lost, stale }

/// Deliberately abnormal inputs to exercise rejections and fault handling.
enum SimAbnormal {
  startWithoutCard('START without card'),
  resumeWhenNotPaused('RESUME when not paused'),
  overcurrentSpike('Overcurrent spike (24 A)'),
  contactorFault('Contactor feedback fault'),
  sensorFault('Current sensor fault'),

  /// One channel only (2026-11-17): the ZMPT101B output is lost (flat at a
  /// rail) while the current channel keeps reporting.
  voltageSensorDisconnected('Voltage sensor disconnected'),

  /// Contacts stuck closed: current keeps flowing after the contactor is
  /// commanded OPEN → CONTACTOR_WELDED (same rule as the firmware).
  weldedContactor('Welded contactor (current while open)');

  const SimAbnormal(this.label);
  final String label;
}

/// Session accounting kept by the virtual wallbox.
class _SimSession {
  _SimSession({required this.recorder, required this.startT, required this.houseKwhAtStart, required this.settingA});
  final SessionRecorder recorder;
  final Duration startT;
  final double houseKwhAtStart;
  final double settingA;
  Duration energized = Duration.zero;
  final Map<PauseCause, Duration> paused = {for (final c in PauseCause.values) c: Duration.zero};
  final Map<PauseCause, int> pauseCount = {for (final c in PauseCause.values) c: 0};
  double sumV = 0, sumI = 0, sumP = 0;
  int n = 0;
  double minV = double.infinity;
  Duration? targetReachedT;
  Duration? endT;
  SessionFinalStatus? finalStatus;
  Duration linkLost = Duration.zero;
  Duration stale = Duration.zero;
}

/// Everything the comparison layer needs about one simulated session.
/// Plain data — no reference to the engine.
class SimSessionSummary {
  const SimSessionSummary({
    required this.sessionId,
    required this.startTime,
    required this.chargerSettingA,
    required this.nominalVoltageV,
    required this.assumptions,
    required this.targetAcWh,
    required this.monthToDateKwhAtStart,
    required this.tariff,
    required this.elapsed,
    required this.energized,
    required this.paused,
    required this.pauseCount,
    required this.energyWh,
    required this.costEgp,
    required this.averageVoltage,
    required this.averageCurrent,
    required this.averagePowerW,
    required this.minVoltage,
    required this.noisePct,
    required this.driftPctPerHour,
    required this.linkLost,
    required this.stale,
    required this.events,
    this.targetReachedAfter,
    this.finalStatus,
  });

  final String sessionId;
  final DateTime startTime;

  /// Inputs shared with the Twin (declared scenario inputs, not internals).
  final double chargerSettingA;
  final double nominalVoltageV;
  final ChargingAssumptions assumptions;
  final double? targetAcWh;
  final double monthToDateKwhAtStart;
  final ElectricityTariff tariff;

  /// Outcomes.
  final Duration elapsed;
  final Duration energized;
  final Map<PauseCause, Duration> paused;
  final Map<PauseCause, int> pauseCount;
  final double energyWh;
  final double costEgp;
  final double? averageVoltage;
  final double? averageCurrent;
  final double? averagePowerW;
  final double? minVoltage;
  final double noisePct;
  final double driftPctPerHour;
  final Duration linkLost;
  final Duration stale;
  final Duration? targetReachedAfter;
  final SessionFinalStatus? finalStatus;

  /// Events from the start of this session on (offset = event.at − start).
  final List<SimEvent> events;

  bool get isActive => finalStatus == null;
  DateTime? get completionTime => targetReachedAfter == null ? null : startTime.add(targetReachedAfter!);
}

/// What the Simulator screen shows (one consistent instant).
class SimSnapshot {
  const SimSnapshot({
    required this.simTime,
    required this.t,
    required this.speed,
    required this.state,
    required this.rfid,
    required this.requestedOn,
    required this.contactorClosed,
    required this.measurements,
    required this.houseA,
    required this.houseTotalA,
    required this.lmState,
    required this.lmReason,
    required this.monthToDateKwh,
    required this.sessionEnergyWh,
    required this.sessionDuration,
    required this.sessionCostEgp,
    required this.label,
    required this.linkMode,
    required this.faults,
    required this.chargerSettingA,
    required this.voltageOverride,
    required this.noisePct,
    required this.driftPctPerHour,
    required this.gridAvailable,
    required this.authId,
  });

  final DateTime simTime;
  final Duration t;
  final int speed;
  final ChargingStatus state;
  final RfidState rfid;

  /// Requested by virtual commands (null = nothing requested yet).
  final bool? requestedOn;

  /// The simulated contactor (what the virtual firmware decided).
  final bool contactorClosed;
  final ElectricalMeasurements measurements;
  final double houseA;
  final double houseTotalA;
  final LmState lmState;
  final String? lmReason;
  final double monthToDateKwh;
  final double? sessionEnergyWh;
  final Duration? sessionDuration;
  final double? sessionCostEgp;
  final DataLabel label;
  final SimLinkMode linkMode;
  final Set<FaultCode> faults;
  final double chargerSettingA;
  final double? voltageOverride;
  final double noisePct;
  final double driftPctPerHour;
  final bool gridAvailable;
  final String? authId;
}

class VirtualWallbox {
  VirtualWallbox({SimConfig config = const SimConfig(), DateTime? day})
      // ignore: prefer_initializing_formals
      : _config = config,
        _day = day ?? DateTime(2026, 10, 26) {
    _init();
  }

  static const window = Duration(milliseconds: 250);

  /// Physics step at 600× (Demo Mode): 1 s instead of 250 ms keeps the UI
  /// thread free on a phone (≈ 4× fewer steps). Every safety timer is defined
  /// in seconds (overcurrent 2 s, welded 5 s, undervoltage 10 s, no-load 20 s),
  /// so behaviour is unchanged; only the overvoltage vote (5 windows) is
  /// debounced over 5 s instead of 1.25 s.
  static const fastWindow = Duration(seconds: 1);
  static const speeds = [1, 10, 60, 600];
  static const _authWindow = Duration(seconds: 90); // real time
  static const _startBinding = Duration(seconds: 60); // real time
  static const _cardCheck = Duration(milliseconds: 1300); // real time
  static const _noLoadComplete = Duration(seconds: 20);
  static const _overcurrentTrip = Duration(seconds: 2);
  static const _voltageWindows = 5;
  static const _validUser = 'Owner';

  SimConfig _config;
  final DateTime _day;
  SimConfig get config => _config;

  late math.Random _rng;
  int _speed = 1;
  int get speed => _speed;

  // Clocks.
  Duration _t = Duration.zero; // sim, monotonic since start of run
  Duration _real = Duration.zero; // real elapsed
  late DateTime _simStart;
  DateTime get simNow => _simStart.add(_t);
  Duration get simElapsed => _t;

  // Wallbox state (mirrors the firmware controller).
  ChargingStatus _state = ChargingStatus.idle;
  RfidState _rfid = RfidState.ready;
  bool _contactor = false;
  bool _lastContactor = false;
  bool? _requestedOn;
  bool _grid = true;
  // Run 4 Egyptian grid behaviour (SIMULATED): scheduled outage, VA-Protector
  // undervoltage trip (supply cut by the protector; software only observes),
  // surge when the supply returns.
  Duration? _outageUntil;
  double _surgeOnRestoreV = 0;
  Duration? _surgeUntil;
  bool _protectorTripped = false;
  Duration? _protectorOkSince;
  static const vaProtectorUvV = 190.0;
  static const vaProtectorRestoreDelay = Duration(seconds: 60);
  final Set<FaultCode> _faults = {};
  late LoadManager _lm;
  bool _pausedByLm = false;
  UndervoltagePolicy _uv = UndervoltagePolicy();
  bool _pausedByUv = false;
  int _voltageVotes = 0;
  Duration _overcurrentFor = Duration.zero;
  Duration _noLoadFor = Duration.zero;
  double _autoStopWh = 0;
  double _limitA = 20;
  String _name = 'Virtual Wallbox';

  // Authorization (real-time timers so a human can follow at 60×).
  Duration? _authDeadline;
  Duration? _cardCheckUntil;
  bool _cardValid = false;
  String? _authId;
  Duration? _authIdUntil;
  int _authNo = 0;
  String? _authorizedUser;

  // Electrical.
  double _vSource = 230;
  double? _vOverride;
  double? _slewVPerMin;
  double _ev = 0;
  double _drift = 0;
  double _noisePct = 0;
  double _driftPctPerHour = 0;
  double _chargerA = 16;
  double _spikeA = 0;
  Duration? _spikeUntil;
  double _ocSpikeA = 0;
  bool _welded = false;
  Duration? _weldedAboveSince;
  static const weldedThresholdA = 4.0;
  static const weldedRaise = Duration(seconds: 5);
  Duration? _ocSpikeUntil;
  double _houseRep = 0;
  late ElectricalMeasurements _m;
  double _energyWh = 0; // what the (virtual) meter integrates
  double _trueWh = 0; // what actually flowed (vehicle side of the model)
  double _mtdHouseKwh = 0;
  double _mtdEvKwh = 0;

  // Link.
  SimLinkMode _link = SimLinkMode.online;
  Duration? _linkUntil;

  // Sessions.
  _SimSession? _session;
  _SimSession? _lastSession;
  final List<ChargingSession> history = [];
  int _sessionNo = 0;

  // Schedule + log.
  final Set<int> _done = {};
  final List<SimEvent> _log = [];
  List<SimEvent> get events => List.unmodifiable(_log);

  void _init() {
    _houseMinute = -1; // new run → re-read the house profile
    _rng = math.Random(_config.seed);
    _t = Duration.zero;
    _real = Duration.zero;
    final day = _config.startDate ?? _day;
    _simStart = DateTime(day.year, day.month, day.day, _config.startHour, _config.startMinute);
    _state = ChargingStatus.idle;
    _rfid = RfidState.ready;
    _contactor = _lastContactor = false;
    _requestedOn = null;
    _grid = true;
    _faults.clear();
    _pausedByLm = _pausedByUv = false;
    _uv = UndervoltagePolicy();
    _voltageVotes = 0;
    _overcurrentFor = _noLoadFor = Duration.zero;
    _autoStopWh = 0;
    _limitA = _config.currentLimitA;
    _authDeadline = _cardCheckUntil = _authIdUntil = null;
    _authId = _authorizedUser = null;
    _vSource = _config.nominalVoltageV;
    _vOverride = _slewVPerMin = null;
    _outageUntil = _surgeUntil = _protectorOkSince = null;
    _protectorTripped = false;
    _surgeOnRestoreV = 0;
    _ev = _drift = 0;
    _noisePct = _config.noisePct;
    _driftPctPerHour = _config.driftPctPerHour;
    _chargerA = ChargerSetting.clamp(_config.chargerSettingA);
    _spikeA = _ocSpikeA = 0;
    _welded = false;
    _weldedAboveSince = null;
    _spikeUntil = _ocSpikeUntil = null;
    _energyWh = _trueWh = 0;
    _mtdHouseKwh = _config.monthToDateHouseKwh;
    _mtdEvKwh = 0;
    _link = SimLinkMode.online;
    _linkUntil = null;
    _session = _lastSession = null;
    history.clear();
    _sessionNo = 0;
    _done.clear();
    _log.clear();
    _houseRep = _config.houseProfile.baseCurrentA(simNow);
    _m = ElectricalMeasurements(timestamp: simNow, voltage: _vSource, current: 0, power: 0, energy: 0, frequency: 50);
    // Warm-up: the house CT has been reading for 61 s before the run starts,
    // so load management is OK (the firmware boots UNAVAILABLE).
    _lm = LoadManager(LmConfig(limitA: _config.houseLimitA));
    for (var w = 0; w <= 244; w++) {
      _lm.update(valid: true, houseA: _houseRep, now: Duration(milliseconds: -61000 + w * 250));
    }
    _logEvent(SimEventKind.info, 'Virtual wallbox ready (simulation, no hardware).');
  }

  /// Back to the start of the run with the current configuration.
  void reset([SimConfig? config]) {
    final keep = _speed;
    if (config != null) _config = config;
    _init();
    _speed = keep;
  }

  // ───────────────────────── Time ─────────────────────────

  void setSpeed(int s) {
    if (!speeds.contains(s) || s == _speed) return;
    _speed = s;
    _logEvent(SimEventKind.speedChanged, 'Time acceleration $s×.');
  }

  /// Advance by REAL elapsed time (× speed for the physics).
  void advance(Duration realDt) {
    _real += realDt;
    _realTimers();
    _advanceSim(realDt * _speed);
  }

  /// Advance sim time directly (tests, fast-forward). Real-time timers are
  /// advanced by the equivalent real time.
  void advanceSim(Duration simDt) {
    _real += Duration(microseconds: simDt.inMicroseconds ~/ _speed);
    _realTimers();
    _advanceSim(simDt);
  }

  void _advanceSim(Duration simDt) {
    var left = simDt;
    final w = _speed >= 600 ? fastWindow : window;
    while (left > Duration.zero) {
      final dt = left < w ? left : w;
      _step(dt);
      left -= dt;
    }
  }

  void _realTimers() {
    if (_cardCheckUntil != null && _real >= _cardCheckUntil!) {
      _cardCheckUntil = null;
      _cardResult(_cardValid);
    }
    if (_authDeadline != null && _real >= _authDeadline! &&
        (_state == ChargingStatus.authenticationRequired || _state == ChargingStatus.ready)) {
      _toIdle();
      _logEvent(SimEventKind.rfid, 'Authorization expired. Tap the card again.');
    }
    if (_authIdUntil != null && _real >= _authIdUntil!) {
      _authId = null;
      _authIdUntil = null;
    }
  }

  // ───────────────────────── Physics ─────────────────────────

  double _gauss() {
    final u1 = math.max(_rng.nextDouble(), 1e-12);
    final u2 = _rng.nextDouble();
    return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2);
  }

  double _noisy(double x) => _noisePct <= 0 ? x : x * (1 + _noisePct / 100 * _gauss());

  /// The vehicle accepts the TRUE energy; a drifting meter does not change
  /// when it is full, only what is reported.
  bool get _vehicleDrawing {
    final target = _config.targetAcWh;
    return target == null || _trueWh < target;
  }

  double get _socPct {
    final v = _config.vehicle;
    if (v == null) return 0;
    final batteryWh = ChargingMath.batteryWh(_trueWh, _config.assumptions.chargerEfficiency);
    return v.startSocPct + batteryWh / (v.capacityKwh * 1000) * 100;
  }

  // House profiles change at most every 15 min: re-read the base current once
  // per simulated minute (DateTime local-time breakdowns are costly at 600×).
  int _houseMinute = -1;
  double _houseBase = 0;
  HouseProfile? _houseFor;
  double _houseBaseA() {
    final minute = _t.inMinutes;
    if (minute != _houseMinute || _houseFor != _config.houseProfile) {
      _houseMinute = minute;
      _houseFor = _config.houseProfile;
      _houseBase = _config.houseProfile.baseCurrentA(simNow);
    }
    return _houseBase;
  }

  void _step(Duration dt) {
    _t += dt;
    final s = dt.inMicroseconds / 1e6;
    final linkThisWindow = _link; // state during this window (before expiries at its end)
    _runSchedule();
    _expire();

    // House base load (truth).
    final houseTrue = _grid
        ? math.max(0.0, _houseBaseA() + (_spikeUntil != null ? _spikeA : 0) + 0.15 * _gauss())
        : 0.0;

    _gridEvents();

    // Source voltage: slews toward an override, else wanders near nominal.
    final target = _vOverride ?? _config.nominalVoltageV;
    if (_slewVPerMin != null && _vOverride != null) {
      final maxStep = _slewVPerMin! * s / 60;
      _vSource += (target - _vSource).clamp(-maxStep, maxStep);
    } else if (_vOverride != null) {
      _vSource = target;
    } else {
      _vSource += 0.03 * (target - _vSource) * s + 0.15 * math.sqrt(s) * _gauss();
    }

    // EV current: set MANUALLY on the portable charger; flows only through the
    // closed (virtual) contactor while the vehicle accepts energy.
    double demand = 0;
    if (_contactor && _grid && _vehicleDrawing) {
      final taper = _config.assumptions.taperEnabled && _config.vehicle != null
          ? ChargingMath.taperFactor(_socPct, _config.assumptions.taperStartSocPct)
          : 1.0;
      demand = _chargerA * taper;
    }
    if (_ocSpikeUntil != null && _contactor && _grid) demand = _ocSpikeA;
    // Welded contacts: the vehicle keeps drawing although the contactor is open.
    if (_welded && !_contactor && _grid) demand = _chargerA;
    if (demand == 0) {
      _ev = 0;
    } else {
      _ev += (demand - _ev) * (1 - math.exp(-s / 2.0));
    }

    final vSrc = _surgeUntil != null && _t < _surgeUntil! ? _surgeOnRestoreV : _vSource;
    final vTrue = _grid ? vSrc - (houseTrue + _ev) * _config.supplyResistanceOhm : 0.0;
    _drift += _driftPctPerHour / 100 * s / 3600;

    // What the (virtual) sensors report.
    final pf = _config.assumptions.powerFactor;
    final vRep = _grid ? _noisy(vTrue) : 0.0;
    final iRep = _ev > 0.05 ? math.max(0.0, _noisy(_ev) * (1 + _drift)) : 0.0;
    _houseRep = math.max(0.0, _noisy(houseTrue));
    final pRep = iRep > 0.1 ? ChargingMath.activePowerW(vRep, iRep, pf) : 0.0;
    final energized = _contactor && _grid;
    if (energized) {
      _trueWh += ChargingMath.energyWh(ChargingMath.activePowerW(vTrue, _ev, pf), dt);
      final e = ChargingMath.energyWh(pRep, dt);
      _energyWh += e;
      _mtdEvKwh += e / 1000;
    }
    _mtdHouseKwh += ChargingMath.energyWh(ChargingMath.activePowerW(vRep, _houseRep, pf), dt) / 1000;
    // Per-channel validity (same contract as firmware 1.6.0): a faulted
    // channel reports no value; the other channel stays visible; power / PF
    // need both channels.
    final vOk = !_faults.contains(FaultCode.voltageSensor), iOk = !_faults.contains(FaultCode.currentSensor);
    _m = ElectricalMeasurements(
      timestamp: simNow,
      voltage: vOk ? vRep : null,
      current: iOk ? iRep : null,
      power: vOk && iOk ? pRep : null,
      energy: _energyWh,
      frequency: vOk && _grid ? 50 + 0.02 * _gauss() : null,
      powerFactor: vOk && iOk && iRep > 0.1 ? pf : null,
    );

    final ses = _session;
    if (ses != null) {
      ses.recorder.add(_m, energized: energized);
      if (energized && iRep > 0.1) {
        // Time the vehicle actually draws current through the closed contactor.
        ses.energized += dt;
        ses.sumV += vRep;
        ses.sumI += iRep;
        ses.sumP += pRep;
        ses.n++;
        if (vRep < ses.minV) ses.minV = vRep;
      }
      if (_state == ChargingStatus.paused) {
        final c = _pausedByLm
            ? PauseCause.loadManager
            : _pausedByUv
                ? PauseCause.undervoltage
                : PauseCause.user;
        ses.paused[c] = ses.paused[c]! + dt;
      }
      if (linkThisWindow == SimLinkMode.lost) ses.linkLost += dt;
      if (linkThisWindow == SimLinkMode.stale) ses.stale += dt;
      final tgt = _config.targetAcWh;
      if (ses.targetReachedT == null && tgt != null && _trueWh >= tgt) {
        ses.targetReachedT = _t;
        _logEvent(SimEventKind.targetReached, 'Vehicle stopped drawing current (target ${(tgt / 1000).toStringAsFixed(1)} kWh reached).');
      }
    }
    _detectWelded(iRep);
    _supervise(dt, vRep, iRep);
  }

  /// What the firmware's supervision does each window (same order).
  void _supervise(Duration dt, double v, double i) {
    // Overvoltage (> 253 V), debounced like the firmware (blocking fault).
    if (_grid) {
      final bad = v > 253;
      _voltageVotes = bad ? math.max(1, _voltageVotes + 1) : math.min(-1, _voltageVotes - 1);
      if (bad && _voltageVotes >= _voltageWindows && !_faults.contains(FaultCode.voltageOutOfRange)) {
        _faults.add(FaultCode.voltageOutOfRange);
        _logEvent(SimEventKind.faultRaised, 'Supply voltage ${v.toStringAsFixed(0)} V above 253 V (firmware limit).', value: v);
      } else if (!bad && _voltageVotes <= -_voltageWindows && _faults.contains(FaultCode.voltageOutOfRange)) {
        _faults.remove(FaultCode.voltageOutOfRange);
        _logEvent(SimEventKind.faultCleared, 'Supply voltage back in range (${v.toStringAsFixed(0)} V).', value: v);
      }
      _voltageVotes = _voltageVotes.clamp(-_voltageWindows, _voltageWindows);
    }

    // Undervoltage policy (Run 6): < 195 V for 10 s continuously → PAUSE;
    // resume only through the common automatic-resume path below.
    final uvBefore = _uv.state;
    _uv.update(valid: _grid, v: v, now: _t);
    if (_uv.state != uvBefore) {
      _logEvent(
          _uv.state == UvState.undervoltage ? SimEventKind.faultRaised : SimEventKind.faultCleared,
          _uv.state == UvState.undervoltage
              ? 'Undervoltage: below ${_uv.config.stopBelowV.toStringAsFixed(0)} V for ${_uv.config.stopAfter.inSeconds} s '
                  '(${v.toStringAsFixed(0)} V). Charging not allowed.'
              : 'Supply voltage ≥ ${_uv.config.resumeAtV.toStringAsFixed(0)} V for ${_uv.config.resumeAfter.inSeconds} s. '
                  'Undervoltage cleared.',
          value: v);
    }
    if (_uv.state == UvState.undervoltage && _state == ChargingStatus.charging) {
      _contactor = false;
      _state = ChargingStatus.paused;
      _pausedByUv = true;
      _session?.pauseCount[PauseCause.undervoltage] = _session!.pauseCount[PauseCause.undervoltage]! + 1;
      _logEvent(SimEventKind.pausedByUndervoltage,
          'Charging paused: undervoltage (${v.toStringAsFixed(0)} V). Resumes automatically at ≥ '
          '${_uv.config.resumeAtV.toStringAsFixed(0)} V for ${_uv.config.resumeAfter.inSeconds} s.',
          value: v);
    }

    // House load management: the main CT sees the house AND the EV.
    if (_contactor != _lastContactor) {
      _lastContactor = _contactor;
      _lm.noteSwitch(_t);
    }
    final lmBefore = _lm.state;
    _lm.update(valid: _grid, houseA: _houseRep + i, now: _t);
    if (_lm.state != lmBefore) {
      _logEvent(SimEventKind.info, 'Load management ${_lm.state.wire}${_lm.reason() == null ? '' : ': ${_lm.reason()}'}.');
    }

    if (_blocking.isNotEmpty) {
      const trippable = {
        ChargingStatus.charging, ChargingStatus.paused, ChargingStatus.ready,
        ChargingStatus.authenticationRequired, ChargingStatus.idle, ChargingStatus.completed,
      };
      if (trippable.contains(_state) && _grid) _trip();
      return;
    }
    if (_state == ChargingStatus.fault && _grid) {
      _toIdle();
      _logEvent(SimEventKind.faultCleared, 'All faults cleared. Wallbox ready.');
      return;
    }

    if (_lm.state != LmState.ok && _state == ChargingStatus.charging) {
      _contactor = false;
      _state = ChargingStatus.paused;
      _pausedByLm = true;
      _session?.pauseCount[PauseCause.loadManager] = _session!.pauseCount[PauseCause.loadManager]! + 1;
      _logEvent(SimEventKind.pausedByLoadManager, 'Charging paused by load management: ${_lm.reason()}.', value: _houseRep + i);
      return;
    }
    // The ONE automatic-resume path (firmware core/AutoResume.h): every automatic
    // cause cleared + preconditions + minimum switch interval.
    if (_state == ChargingStatus.paused && (_pausedByLm || _pausedByUv)) {
      if (_lm.state == LmState.ok && _uv.chargingAllowed && _lm.autoResumeAllowed(_t) && _preconditions() == null) {
        final byUv = _pausedByUv;
        _contactor = true;
        _state = ChargingStatus.charging;
        _pausedByLm = _pausedByUv = false;
        _logEvent(
            SimEventKind.resumed,
            byUv
                ? 'Charging resumed automatically: supply voltage back to normal.'
                : 'Charging resumed by load management (house ${_houseRep.toStringAsFixed(1)} A).');
      }
    }
    if (_state != ChargingStatus.paused) _pausedByLm = _pausedByUv = false;

    if (_state != ChargingStatus.charging) {
      _overcurrentFor = _noLoadFor = Duration.zero;
      return;
    }
    // Software overcurrent cutoff (not a protective device).
    _overcurrentFor = i > _limitA + 0.5 ? _overcurrentFor + dt : Duration.zero;
    if (_overcurrentFor > _overcurrentTrip) {
      _faults.add(FaultCode.overcurrent);
      _logEvent(SimEventKind.faultRaised, 'Current exceeded the ${_limitA.toStringAsFixed(0)} A limit. Charging stopped.', value: i);
      _trip();
      return;
    }
    // Vehicle stopped drawing current → session complete.
    _noLoadFor = i < 0.5 ? _noLoadFor + dt : Duration.zero;
    if (_noLoadFor > _noLoadComplete) {
      _endSession(SessionFinalStatus.completed, ChargingStatus.completed);
      return;
    }
    if (_autoStopWh > 0 && _energyWh >= _autoStopWh) {
      _endSession(SessionFinalStatus.autoStopped, ChargingStatus.completed);
    }
  }

  Set<FaultCode> get _blocking => _faults.where((f) => f != FaultCode.rfidReader).toSet();

  CommandRejection? _preconditions() {
    if (!_grid) return CommandRejection.gridUnavailable;
    if (_faults.contains(FaultCode.voltageSensor) || _faults.contains(FaultCode.currentSensor)) {
      return CommandRejection.sensorFault;
    }
    if (_blocking.isNotEmpty) return CommandRejection.activeFault;
    if (!_uv.chargingAllowed) return CommandRejection.undervoltage;
    if (_lm.state == LmState.unavailable) return CommandRejection.houseCtUnavailable;
    if (_lm.state == LmState.paused) return CommandRejection.houseLoadHigh;
    return null;
  }

  // ───────────────────────── Commands (origin SIM only) ─────────────────────────

  CommandResult handle(CommandRequest r) {
    if (r.origin != DataSource.sim) {
      _logEvent(SimEventKind.commandRejected, '${r.command.wire} refused: the virtual wallbox only accepts SIM-origin commands.');
      return const CommandResult.rejected(CommandRejection.unsupported);
    }
    // Comm-loss gate, same as the firmware (CommLink.h): while OFFLINE only STOP
    // passes (Run 7); everything else is refused with OFFLINE.
    if (_link == SimLinkMode.lost && r.command != WallboxCommand.stopCharging) {
      _logEvent(SimEventKind.commandRejected, '${r.command.wire} rejected (OFFLINE): only STOP is accepted while offline.');
      return const CommandResult.rejected(CommandRejection.offline);
    }
    final res = _apply(r);
    if (res.ok) {
      if (r.command == WallboxCommand.startCharging || r.command == WallboxCommand.resumeCharging) _requestedOn = true;
      if (r.command == WallboxCommand.stopCharging || r.command == WallboxCommand.pauseCharging) _requestedOn = false;
    } else {
      _logEvent(SimEventKind.commandRejected, '${r.command.wire} rejected (${res.rejection!.wire}) in state ${_state.wire}.');
    }
    return res;
  }

  CommandResult _apply(CommandRequest r) {
    const ok = CommandResult.ok();
    switch (r.command) {
      case WallboxCommand.requestAuthorization:
        if (!_grid) return const CommandResult.rejected(CommandRejection.gridUnavailable);
        if (_blocking.isNotEmpty) return const CommandResult.rejected(CommandRejection.activeFault);
        switch (_state) {
          case ChargingStatus.idle || ChargingStatus.completed || ChargingStatus.authenticationRequired:
            _state = ChargingStatus.authenticationRequired;
            _rfid = _faults.contains(FaultCode.rfidReader) ? RfidState.error : RfidState.ready;
            _authDeadline = _real + _authWindow;
            return ok;
          case ChargingStatus.ready:
            return ok;
          default:
            return const CommandResult.rejected(CommandRejection.invalidState);
        }
      case WallboxCommand.cancelAuthorization:
        if (_state == ChargingStatus.authenticationRequired ||
            _state == ChargingStatus.ready ||
            _state == ChargingStatus.authenticating) {
          _toIdle();
          return ok;
        }
        return const CommandResult.rejected(CommandRejection.invalidState);
      case WallboxCommand.startCharging:
        final pre = _preconditions();
        if (pre != null) return CommandResult.rejected(pre);
        if (_state != ChargingStatus.ready) return const CommandResult.rejected(CommandRejection.notAuthorized);
        if (_authId == null || (r.authId != null && r.authId != _authId)) {
          return const CommandResult.rejected(CommandRejection.staleAuthorization);
        }
        _authId = _authIdUntil = _authDeadline = null; // single use
        _openSession();
        _contactor = true;
        _state = ChargingStatus.charging;
        return ok;
      case WallboxCommand.stopCharging:
        if (_state != ChargingStatus.charging && _state != ChargingStatus.paused) {
          return const CommandResult.rejected(CommandRejection.invalidState);
        }
        _endSession(SessionFinalStatus.stoppedByUser, ChargingStatus.completed);
        return ok;
      case WallboxCommand.pauseCharging:
        if (_state != ChargingStatus.charging) return const CommandResult.rejected(CommandRejection.invalidState);
        _contactor = false;
        _state = ChargingStatus.paused;
        _pausedByLm = false;
        _session?.pauseCount[PauseCause.user] = _session!.pauseCount[PauseCause.user]! + 1;
        _logEvent(SimEventKind.pausedByUser, 'Charging paused (virtual command). Session stays open.');
        return ok;
      case WallboxCommand.resumeCharging:
        final pre = _preconditions();
        if (pre != null) return CommandResult.rejected(pre);
        if (_state != ChargingStatus.paused) return const CommandResult.rejected(CommandRejection.invalidState);
        _contactor = true;
        _state = ChargingStatus.charging;
        _pausedByLm = false;
        _logEvent(SimEventKind.resumed, 'Charging resumed (virtual command).');
        return ok;
      case WallboxCommand.clearFaults:
        _faults.removeWhere((f) =>
            f == FaultCode.overcurrent || f == FaultCode.invalidMeasurement || f == FaultCode.contactorWelded);
        if (_state == ChargingStatus.fault && _blocking.isEmpty) _toIdle();
        return _blocking.isEmpty ? ok : const CommandResult.rejected(CommandRejection.activeFault);
      case WallboxCommand.setConfig:
        final c = r.config;
        if (c?.currentLimitA != null) _limitA = c!.currentLimitA!.clamp(6.0, 25.0).toDouble();
        if (c?.autoStopEnergyWh != null) _autoStopWh = math.max(0, c!.autoStopEnergyWh!);
        if (c?.name != null && c!.name!.trim().isNotEmpty) _name = c.name!.trim();
        _logEvent(SimEventKind.info, 'Virtual wallbox configuration updated.');
        return ok;
      default:
        return const CommandResult.rejected(CommandRejection.unsupported);
    }
  }

  /// Virtual card at the virtual reader. Local: works while the app link is
  /// lost (Run 6 comm-loss policy) — the session owner's card stops charging.
  void presentCard({required bool valid}) {
    if (!_grid) return;
    if (valid && (_state == ChargingStatus.charging || _state == ChargingStatus.paused)) {
      _endSession(SessionFinalStatus.stoppedByUser, ChargingStatus.completed);
      _logEvent(SimEventKind.rfid, 'Charging stopped by card ($_validUser)${_link == SimLinkMode.lost ? ' while offline' : ''}.');
      return;
    }
    if (_link == SimLinkMode.lost) return;  // a new authorization needs the app (START is remote)
    if (_faults.contains(FaultCode.rfidReader)) {
      _logEvent(SimEventKind.rfid, 'Card reader error (simulated fault).');
      return;
    }
    const allowed = {ChargingStatus.idle, ChargingStatus.authenticationRequired, ChargingStatus.completed};
    if (!allowed.contains(_state)) return;
    _state = ChargingStatus.authenticating;
    _rfid = RfidState.ready;
    _cardValid = valid;
    _cardCheckUntil = _real + _cardCheck;
  }

  void _cardResult(bool valid) {
    if (_state != ChargingStatus.authenticating) return;
    if (valid) {
      _rfid = RfidState.authenticated;
      _authorizedUser = _validUser;
      _state = ChargingStatus.ready;
      _authDeadline = _real + _authWindow;
      _authId = 'sim-auth-${++_authNo}';
      _authIdUntil = _real + _startBinding;
      _logEvent(SimEventKind.rfid, 'Virtual card verified ($_validUser).');
    } else {
      _rfid = RfidState.denied;
      _state = ChargingStatus.authenticationRequired;
      _logEvent(SimEventKind.rfid, 'Unknown virtual card denied.');
    }
  }

  /// Request authorization, accept a virtual card immediately and START.
  CommandResult quickStart() {
    if (_state == ChargingStatus.charging) return const CommandResult.ok();
    final a = handle(const CommandRequest(WallboxCommand.requestAuthorization, origin: DataSource.sim));
    if (!a.ok) return a;
    if (_state != ChargingStatus.ready) {
      _state = ChargingStatus.authenticating;
      _cardResult(true);
    }
    return handle(CommandRequest(WallboxCommand.startCharging, origin: DataSource.sim, authId: _authId));
  }

  // ───────────────────────── Scenario controls ─────────────────────────

  void setChargerSetting(double amps) {
    final a = ChargerSetting.clamp(amps);
    if (a == _chargerA) return;
    _chargerA = a;
    _logEvent(SimEventKind.chargerSettingChanged,
        'Portable charger set to ${a.toStringAsFixed(0)} A (manual setting on the charger, not a wallbox command).', value: a);
  }

  void setVoltageOverride(double? volts, {double? slewVPerMin}) {
    _vOverride = volts;
    _slewVPerMin = slewVPerMin;
    _logEvent(SimEventKind.voltageChanged,
        volts == null ? 'Supply voltage back to nominal.' : 'Supply voltage → ${volts.toStringAsFixed(0)} V${slewVPerMin == null ? '' : ' (sagging ${slewVPerMin.toStringAsFixed(1)} V/min)'}.',
        value: volts);
  }

  void setNoise({double? noisePct, double? driftPctPerHour}) {
    if (noisePct != null) _noisePct = noisePct.clamp(0, 20).toDouble();
    if (driftPctPerHour != null) _driftPctPerHour = driftPctPerHour.clamp(-20, 20).toDouble();
    _logEvent(SimEventKind.noiseChanged,
        'Sensor noise ${_noisePct.toStringAsFixed(1)} %, drift ${_driftPctPerHour.toStringAsFixed(1)} %/h.', value: _noisePct);
  }

  void setHouseProfile(HouseProfile p) {
    if (p == _config.houseProfile) return;
    _config = _config.copyWith(houseProfile: p);
    _logEvent(SimEventKind.info, 'House load source: ${p.label}.');
  }

  /// House load spike (sim time).
  void houseSpike(double amps, Duration duration) {
    _spikeA = amps;
    _spikeUntil = _t + duration;
    _logEvent(SimEventKind.houseSpike, 'House load +${amps.toStringAsFixed(0)} A for ${duration.inMinutes} min.', value: amps);
  }

  void loseLink(Duration duration) {
    _link = SimLinkMode.lost;
    _linkUntil = _t + duration;
    _logEvent(SimEventKind.linkLost,
        'Connection lost (simulated) for ${_fmtDur(duration)}. OFFLINE: charging continues locally, remote START/config refused, STOP still accepted.');
  }

  void staleTelemetry(Duration duration) {
    _link = SimLinkMode.stale;
    _linkUntil = _t + duration;
    _logEvent(SimEventKind.telemetryStale, 'Telemetry frozen (stale) for ${_fmtDur(duration)}.');
  }

  void restoreLink() {
    if (_link == SimLinkMode.online) return;
    final was = _link;
    _link = SimLinkMode.online;
    _linkUntil = null;
    _logEvent(was == SimLinkMode.lost ? SimEventKind.linkRestored : SimEventKind.telemetryResumed,
        was == SimLinkMode.lost ? 'RECONNECTED: buffered data synced, remote commands enabled again.' : 'Telemetry flowing again.');
  }

  void cutGrid({String? reason}) {
    if (!_grid) return;
    if (reason != null) _logEvent(SimEventKind.info, reason);
    _grid = false;
    if (_session != null) _endSession(SessionFinalStatus.gridLoss, ChargingStatus.gridOff);
    _contactor = false;
    _authId = _authorizedUser = null;
    _state = ChargingStatus.gridOff;
    _logEvent(SimEventKind.faultRaised, 'Household grid lost (simulated). EV charging stopped.');
  }

  void restoreGrid() {
    if (_grid) return;
    _grid = true;
    _state = _blocking.isEmpty ? ChargingStatus.idle : ChargingStatus.fault;
    _logEvent(SimEventKind.faultCleared, 'Grid restored. Charging does not resume automatically.');
  }

  /// Mirror of firmware core/WeldedDetector.h: current above 4 A for 5 s while
  /// the contactor is commanded OPEN → CONTACTOR_WELDED (blocking, latched).
  void _detectWelded(double iRep) {
    if (_contactor || iRep <= weldedThresholdA || _faults.contains(FaultCode.voltageSensor) ||
        _faults.contains(FaultCode.currentSensor)) {
      _weldedAboveSince = null;
      return;
    }
    _weldedAboveSince ??= _t;
    if (_t - _weldedAboveSince! >= weldedRaise && _faults.add(FaultCode.contactorWelded)) {
      _logEvent(SimEventKind.faultRaised,
          '${iRep.toStringAsFixed(1)} A with the contactor OPEN for 5 s: possible welded contactor (SIMULATED).');
    }
  }

  void injectFault(FaultCode f) {
    if (_faults.add(f)) _logEvent(SimEventKind.faultRaised, 'Injected fault: ${f.wire}.');
  }

  void clearInjectedFaults() {
    _faults.clear();
    _welded = false;
    _weldedAboveSince = null;
    if (_rfid == RfidState.error) _rfid = RfidState.ready;
    _logEvent(SimEventKind.faultCleared, 'Injected faults cleared.');
  }

  void triggerAbnormal(SimAbnormal a) {
    switch (a) {
      case SimAbnormal.startWithoutCard:
        handle(const CommandRequest(WallboxCommand.startCharging, origin: DataSource.sim));
      case SimAbnormal.resumeWhenNotPaused:
        handle(const CommandRequest(WallboxCommand.resumeCharging, origin: DataSource.sim));
      case SimAbnormal.overcurrentSpike:
        _ocSpikeA = 24;
        _ocSpikeUntil = _t + const Duration(seconds: 6);
        _logEvent(SimEventKind.info, 'Abnormal: vehicle draws 24 A for 6 s.');
      case SimAbnormal.contactorFault:
        injectFault(FaultCode.contactor);
      case SimAbnormal.sensorFault:
        injectFault(FaultCode.currentSensor);
      case SimAbnormal.voltageSensorDisconnected:
        injectFault(FaultCode.voltageSensor);
      case SimAbnormal.weldedContactor:
        _welded = true;
        _logEvent(SimEventKind.info, 'Abnormal: contactor contacts welded — current continues after the contactor opens.');
    }
  }

  // ───────────────────────── Internals ─────────────────────────

  /// Outage expiry, VA-Protector undervoltage trip / automatic reconnect, surge.
  void _gridEvents() {
    if (_outageUntil != null && _t >= _outageUntil!) {
      _outageUntil = null;
      restoreGrid();
      if (_surgeOnRestoreV > 0) {
        _surgeUntil = _t + const Duration(seconds: 3);
        _logEvent(SimEventKind.voltageChanged,
            'Voltage surge ${_surgeOnRestoreV.toStringAsFixed(0)} V for 3 s as the supply returns (simulated transient).',
            value: _surgeOnRestoreV);
      }
    }
    if (_surgeUntil != null && _t >= _surgeUntil!) {
      _surgeUntil = null;
      _surgeOnRestoreV = 0;
    }
    if (_grid && !_protectorTripped && _vSource < vaProtectorUvV) {
      _protectorTripped = true;
      _protectorOkSince = null;
      cutGrid(reason: 'VA-Protector undervoltage trip: supply ${_vSource.toStringAsFixed(0)} V < 190 V — the protector cuts the supply (simulated; software only observes).');
    } else if (_protectorTripped) {
      if (_vSource >= vaProtectorUvV + 10) {
        _protectorOkSince ??= _t;
        if (_t - _protectorOkSince! >= vaProtectorRestoreDelay) {
          _protectorTripped = false;
          _logEvent(SimEventKind.info, 'VA-Protector reconnects after ${vaProtectorRestoreDelay.inSeconds} s of normal voltage.');
          restoreGrid();
        }
      } else {
        _protectorOkSince = null;
      }
    }
  }

  void _runSchedule() {
    final sch = _config.schedule;
    for (var k = 0; k < sch.length; k++) {
      final a = sch[k];
      if (_done.contains(k) || _t < a.at) continue;
      _done.add(k);
      switch (a.kind) {
        case SimActionKind.houseSpike:
          houseSpike(a.value, a.duration);
        case SimActionKind.linkLoss:
          loseLink(a.duration);
        case SimActionKind.staleTelemetry:
          staleTelemetry(a.duration);
        case SimActionKind.voltageOverride:
          setVoltageOverride(a.value, slewVPerMin: a.slewVPerMin);
        case SimActionKind.gridOutage:
          _surgeOnRestoreV = a.value;
          _outageUntil = _t + a.duration;
          cutGrid(reason: 'Power outage (simulated) for ${_fmtDur(a.duration)}.');
        case SimActionKind.stopSession:
          if (_session != null) {
            _logEvent(SimEventKind.info, 'Planned stop time reached.');
            handle(const CommandRequest(WallboxCommand.stopCharging, origin: DataSource.sim));
          }
      }
    }
  }

  void _expire() {
    if (_spikeUntil != null && _t >= _spikeUntil!) {
      _spikeUntil = null;
      _logEvent(SimEventKind.houseSpike, 'House load spike ended.', value: 0);
    }
    if (_ocSpikeUntil != null && _t >= _ocSpikeUntil!) _ocSpikeUntil = null;
    if (_linkUntil != null && _t >= _linkUntil!) restoreLink();
  }

  void _openSession() {
    final id = 'SIM-${(++_sessionNo).toString().padLeft(3, '0')}';
    _energyWh = _trueWh = 0;
    _session = _SimSession(
      recorder: SessionRecorder(
        sessionId: id,
        startTime: simNow,
        authenticationMethod: AuthenticationMethod.rfid,
        userLabel: _authorizedUser,
        sampleEvery: const Duration(seconds: 30),
      ),
      startT: _t,
      houseKwhAtStart: monthToDateKwh,
      settingA: _chargerA,
    );
    _logEvent(SimEventKind.sessionStarted, 'Session $id started at ${_chargerA.toStringAsFixed(0)} A (charger setting).', value: _chargerA);
  }

  void _endSession(SessionFinalStatus status, ChargingStatus next) {
    _contactor = false;
    final s = _session;
    if (s != null) {
      s.endT = _t;
      s.finalStatus = status;
      history.insert(0, s.recorder.snapshot(now: simNow, status: status, endTime: simNow));
      _lastSession = s;
      _session = null;
      _logEvent(SimEventKind.sessionEnded,
          'Session ${s.recorder.sessionId} ended (${status.name}) · ${(_energyWh / 1000).toStringAsFixed(2)} kWh.');
    }
    _authorizedUser = null;
    if (_rfid != RfidState.error) _rfid = RfidState.ready;
    _state = next;
  }

  void _trip() {
    if (_session != null) {
      _endSession(SessionFinalStatus.fault, ChargingStatus.fault);
    } else {
      _contactor = false;
      _authId = _authorizedUser = null;
      _authDeadline = null;
      _state = ChargingStatus.fault;
    }
  }

  void _toIdle() {
    _authDeadline = null;
    _authId = _authorizedUser = null;
    _contactor = false;
    if (_rfid != RfidState.error) _rfid = RfidState.ready;
    _state = ChargingStatus.idle;
  }

  void _logEvent(SimEventKind kind, String message, {double? value}) {
    _log.add(SimEvent(at: _t, simTime: simNow, kind: kind, message: message, value: value));
    if (_log.length > 500) _log.removeAt(0);
  }

  static String _fmtDur(Duration d) => d.inMinutes >= 1 ? '${d.inMinutes} min' : '${d.inSeconds} s';

  // ───────────────────────── Read API ─────────────────────────

  ChargingStatus get state => _state;
  bool get contactorClosed => _contactor;
  SimLinkMode get linkMode => _link;
  ElectricalMeasurements get measurements => _m;
  LmState get lmState => _lm.state;
  UvState get uvState => _uv.state;
  bool get pausedByUndervoltage => _pausedByUv;
  String? get authId => _authId;
  double get monthToDateKwh => _mtdHouseKwh + _mtdEvKwh;
  ChargingSession? get activeSession => _session?.recorder.snapshot(now: simNow);

  DataLabel get label => switch (_link) {
        SimLinkMode.online => DataLabel.simulated,
        SimLinkMode.stale => DataLabel.stale,
        SimLinkMode.lost => DataLabel.offline,
      };

  double _costOf(_SimSession s) => ChargingMath.sessionCostEgp(_config.tariff,
      monthToDateKwh: s.houseKwhAtStart, sessionWh: s.recorder.energyWh);

  SimSnapshot get snapshot {
    final s = _session;
    return SimSnapshot(
      simTime: simNow,
      t: _t,
      speed: _speed,
      state: _state,
      rfid: _rfid,
      requestedOn: _requestedOn,
      contactorClosed: _contactor,
      measurements: _m,
      houseA: _houseRep,
      houseTotalA: _houseRep + (_m.current ?? 0),
      lmState: _lm.state,
      lmReason: _lm.reason(),
      monthToDateKwh: monthToDateKwh,
      sessionEnergyWh: s?.recorder.energyWh,
      sessionDuration: s == null ? null : _t - s.startT,
      sessionCostEgp: s == null ? null : _costOf(s),
      label: label,
      linkMode: _link,
      faults: Set.unmodifiable(_faults),
      chargerSettingA: _chargerA,
      voltageOverride: _vOverride,
      noisePct: _noisePct,
      driftPctPerHour: _driftPctPerHour,
      gridAvailable: _grid,
      authId: _authId,
    );
  }

  /// The running session, else the last finished one; null before any session.
  SimSessionSummary? summary() {
    final s = _session ?? _lastSession;
    if (s == null) return null;
    final end = s.endT ?? _t;
    return SimSessionSummary(
      sessionId: s.recorder.sessionId,
      startTime: s.recorder.startTime,
      chargerSettingA: s.settingA,
      nominalVoltageV: _config.nominalVoltageV,
      assumptions: _config.assumptions,
      targetAcWh: _config.targetAcWh,
      monthToDateKwhAtStart: s.houseKwhAtStart,
      tariff: _config.tariff,
      elapsed: end - s.startT,
      energized: s.energized,
      paused: Map.unmodifiable(s.paused),
      pauseCount: Map.unmodifiable(s.pauseCount),
      energyWh: s.recorder.energyWh,
      costEgp: _costOf(s),
      averageVoltage: s.n == 0 ? null : s.sumV / s.n,
      averageCurrent: s.n == 0 ? null : s.sumI / s.n,
      averagePowerW: s.n == 0 ? null : s.sumP / s.n,
      minVoltage: s.n == 0 ? null : s.minV,
      noisePct: _noisePct,
      driftPctPerHour: _driftPctPerHour,
      linkLost: s.linkLost,
      stale: s.stale,
      targetReachedAfter: s.targetReachedT == null ? null : s.targetReachedT! - s.startT,
      finalStatus: s.finalStatus,
      events: [for (final e in _log) if (e.at >= s.startT && e.at <= end) e],
    );
  }

  /// Per-channel detail in the firmware 1.6.0 shape (SIMULATED provenance).
  SensorReport _sensorReport() {
    final vBad = _faults.contains(FaultCode.voltageSensor), iBad = _faults.contains(FaultCode.currentSensor);
    final vState = vBad ? ChannelState.flatAtRail : (_grid ? ChannelState.ok : ChannelState.noAc);
    final iState = iBad ? ChannelState.flatAtRail : ((_m.current ?? 0) > 0 ? ChannelState.ok : ChannelState.noLoad);
    final reasons = [if (vBad) 'V ${vState.wire}', if (iBad) 'I_car ${iState.wire}'];
    return SensorReport(
      voltage: SensorChannelInfo(state: vState, fault: vBad, calibration: CalProvenance.simulated, sensor: 'SIMULATED', noAcBelowV: 100),
      current: SensorChannelInfo(
        state: iState,
        fault: iBad,
        calibration: CalProvenance.simulated,
        sensor: 'SIMULATED',
        model: CtModel.fitted.wire,
        nominalAPerV: CtModel.fitted.ampsPerVolt,
        noiseCutoffA: 0.4,
      ),
      invalidReason: reasons.isEmpty ? null : reasons.join('; '),
      powerValid: !vBad && !iBad,
    );
  }

  /// Telemetry frame as the app's state layer consumes it. Always SIMULATED.
  WallboxTelemetry frame(int sequence) {
    final status = WallboxStatus(
      deviceId: 'SIM-WB',
      name: _name,
      online: true,
      gridAvailable: _grid,
      charging: _state == ChargingStatus.charging && _contactor,
      contactorState: _faults.contains(FaultCode.contactor) || _faults.contains(FaultCode.contactorWelded)
          ? ContactorState.fault
          : (_contactor ? ContactorState.closed : ContactorState.open),
      rfidState: _rfid,
      backupActive: !_grid,
      voltageSensorStatus: _faults.contains(FaultCode.voltageSensor) ? SensorStatus.error : SensorStatus.ok,
      currentSensorStatus: _faults.contains(FaultCode.currentSensor) ? SensorStatus.error : SensorStatus.ok,
      sensors: _sensorReport(),
      firmwareVersion: 'virtual',
      uptime: _t,
      currentLimitA: _limitA,
      authId: _authId,
      bootId: 'sim',
      loadManagementNote: _lm.reason() == null ? _lm.state.wire : '${_lm.state.wire} — ${_lm.reason()}',
      measurementSource: 'SIMULATED',
      autoStopWh: _autoStopWh,
    );
    return WallboxTelemetry(
      status: status,
      chargingStatus: _state,
      measurements: _m.copyWith(timestamp: DateTime.now()),
      activeSession: activeSession,
      faults: Set.unmodifiable(_faults),
      sequence: sequence,
      origin: DataSource.sim,
    );
  }
}
