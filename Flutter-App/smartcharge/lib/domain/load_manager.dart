// House load management — Dart port of the firmware's
// `firmware/smartcharge_wallbox/src/core/LoadManager.h` (same states, same
// rules, same defaults). Used by the virtual wallbox so the Simulator exercises
// exactly the pause/resume hysteresis the ESP32 applies. Pure Dart.
//
//   OK → PAUSED     house > limit for pauseWindows consecutive VALID windows
//   PAUSED → OK     house < limit − evNominal − margin, sustained resumeHold
//   → UNAVAILABLE   after unavailableWindows consecutive invalid windows
//   Relay           OFF never delayed; automatic ON needs minSwitch since the
//                   last relay switch.
//
// The house reading is the TOTAL house main current (it includes the EV).

enum LmState {
  ok('OK'),
  paused('PAUSED'),
  unavailable('UNAVAILABLE');

  const LmState(this.wire);
  final String wire;
}

class LmConfig {
  const LmConfig({
    this.limitA = 40,
    this.evNominalA = 16,
    this.marginA = 4,
    this.pauseWindows = 5,
    this.resumeHold = const Duration(seconds: 60),
    this.minSwitch = const Duration(seconds: 120),
    this.unavailableWindows = 8,
  });

  final double limitA;
  final double evNominalA;
  final double marginA;
  final int pauseWindows;
  final Duration resumeHold;
  final Duration minSwitch;
  final int unavailableWindows;

  double get resumeBelowA => limitA - evNominalA - marginA;

  LmConfig copyWith({double? limitA, double? evNominalA}) => LmConfig(
        limitA: limitA ?? this.limitA,
        evNominalA: evNominalA ?? this.evNominalA,
        marginA: marginA,
        pauseWindows: pauseWindows,
        resumeHold: resumeHold,
        minSwitch: minSwitch,
        unavailableWindows: unavailableWindows,
      );
}

class LoadManager {
  LoadManager([this.config = const LmConfig()]);

  LmConfig config;

  LmState _state = LmState.unavailable; // no reading yet at boot
  Duration _since = Duration.zero;
  int _over = 0;
  int _invalidRun = 0;
  Duration? _holdSince;
  double? _houseA;
  Duration? _lastSwitch;

  LmState get state => _state;
  bool get chargingAllowed => _state == LmState.ok;
  double? get houseA => _houseA;
  Duration get stateSince => _since;

  /// One measurement window at monotonic time [now].
  void update({required bool valid, required double houseA, required Duration now}) {
    if (!valid) {
      _holdSince = null;
      if (_invalidRun < config.unavailableWindows) _invalidRun++;
      if (_invalidRun >= config.unavailableWindows && _state != LmState.unavailable) _enter(LmState.unavailable, now);
      return;
    }
    _invalidRun = 0;
    _houseA = houseA;
    if (_state == LmState.ok) {
      _over = houseA > config.limitA ? _over + 1 : 0;
      if (_over >= config.pauseWindows) _enter(LmState.paused, now);
      return;
    }
    if (houseA < config.resumeBelowA) {
      _holdSince ??= now;
      if (now - _holdSince! >= config.resumeHold) _enter(LmState.ok, now);
    } else {
      _holdSince = null;
    }
  }

  void noteSwitch(Duration now) => _lastSwitch = now;

  bool autoResumeAllowed(Duration now) =>
      _state == LmState.ok && (_lastSwitch == null || now - _lastSwitch! >= config.minSwitch);

  String? reason() => switch (_state) {
        LmState.ok => null,
        LmState.paused => 'House ${_houseA?.toStringAsFixed(1)} A > limit ${config.limitA.toStringAsFixed(0)} A '
            '(resume < ${config.resumeBelowA.toStringAsFixed(0)} A for ${config.resumeHold.inSeconds} s)',
        LmState.unavailable => 'House CT reading not available',
      };

  void _enter(LmState s, Duration now) {
    _state = s;
    _since = now;
    _over = 0;
    _holdSince = null;
  }
}
