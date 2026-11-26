// Undervoltage policy (Run 6, user-confirmed) — the same rules as the
// firmware's core/UndervoltagePolicy.h, used by the virtual wallbox and shown
// in the app. Replaces the former 207 V lower limit.
//
//   OK → UNDERVOLTAGE   every valid window < stopBelowV for stopAfter
//                       (default 195 V for 10 s); short dips never stop.
//   UNDERVOLTAGE → OK   every valid window >= resumeAtV for resumeAfter
//                       (default 200 V for 30 s, hysteresis).
//   Leaving UNDERVOLTAGE switches nothing: a paused session resumes only via
//   the normal automatic-resume path (preconditions + minimum switch interval).
//   The stop threshold must stay above the VA-Protector trip (190 V).

enum UvState { ok, undervoltage }

class UvConfig {
  const UvConfig({
    this.stopBelowV = 195,
    this.stopAfter = const Duration(seconds: 10),
    this.resumeAtV = 200,
    this.resumeAfter = const Duration(seconds: 30),
  });

  final double stopBelowV;
  final Duration stopAfter;
  final double resumeAtV;
  final Duration resumeAfter;

  /// VA-Protector undervoltage trip (hardware).
  static const protectorTripV = 190.0;

  /// Null when valid, else the reason.
  String? validate() {
    if (!(stopBelowV > protectorTripV)) return 'Stop threshold must be above the 190 V VA-Protector trip.';
    if (stopBelowV > 230) return 'Stop threshold too high.';
    if (!(resumeAtV > stopBelowV)) return 'Resume threshold must be above the stop threshold.';
    if (resumeAtV > 230) return 'Resume threshold too high.';
    if (stopAfter < const Duration(seconds: 1) || stopAfter > const Duration(seconds: 120)) return 'Stop delay must be 1–120 s.';
    if (resumeAfter < const Duration(seconds: 5) || resumeAfter > const Duration(seconds: 1800)) {
      return 'Resume delay must be 5–1800 s.';
    }
    return null;
  }
}

class UndervoltagePolicy {
  UndervoltagePolicy([this.config = const UvConfig()]) : assert(config.validate() == null);

  final UvConfig config;
  UvState _state = UvState.ok;
  Duration? _lowSince, _highSince;

  UvState get state => _state;
  bool get chargingAllowed => _state == UvState.ok;
  bool get lowPending => _state == UvState.ok && _lowSince != null;
  bool get recovering => _state == UvState.undervoltage && _highSince != null;

  /// One measurement window. valid=false: no usable voltage.
  void update({required bool valid, required double v, required Duration now}) {
    if (_state == UvState.ok) {
      if (!valid) return;
      if (v < config.stopBelowV) {
        _lowSince ??= now;
        if (now - _lowSince! >= config.stopAfter) _enter(UvState.undervoltage);
      } else {
        _lowSince = null;
      }
      return;
    }
    if (valid && v >= config.resumeAtV) {
      _highSince ??= now;
      if (now - _highSince! >= config.resumeAfter) _enter(UvState.ok);
    } else {
      _highSince = null;
    }
  }

  void _enter(UvState s) {
    _state = s;
    _lowSince = _highSince = null;
  }
}
