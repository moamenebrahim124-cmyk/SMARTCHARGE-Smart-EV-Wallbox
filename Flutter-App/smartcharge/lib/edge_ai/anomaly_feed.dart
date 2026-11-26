import 'dart:async';

import 'package:flutter/foundation.dart';

import 'anomaly_status.dart';
import 'sim_replay_data.dart';

/// Where the anomaly view gets its data.
enum AnomalyFeedMode {
  /// Replay of the SIM test stream (the same stream the firmware SIM source plays).
  simReplay,

  /// The `anomaly` block of live ESP32 telemetry (REAL or the firmware's own SIM source).
  device,
}

/// Feeds the Edge-AI screen: keeps the latest [AnomalyStatus] and a score
/// history for the chart. Read-only: it never issues a command.
class AnomalyFeed extends ChangeNotifier {
  AnomalyFeed({required this.device, this.historyLength = 180}) {
    device.addListener(_onDevice);
  }

  /// The controller's anomaly block from wallbox telemetry.
  final ValueListenable<AnomalyStatus?> device;
  final int historyLength;

  AnomalyFeedMode _mode = AnomalyFeedMode.simReplay;
  AnomalyStatus? _current;
  final List<double> _scores = [];
  final List<bool> _warnHistory = [];
  Timer? _timer;
  int _pos = 0;
  int _run = 0;
  int _warnings = 0;

  AnomalyFeedMode get mode => _mode;
  AnomalyStatus? get current => _current;
  List<double> get scores => List.unmodifiable(_scores);
  List<bool> get warnHistory => List.unmodifiable(_warnHistory);
  bool get replaying => _timer != null;
  int get position => _pos;
  int get warnings => _warnings;
  static int get replayFrames => simReplayScoreMilli.length;

  void setMode(AnomalyFeedMode m) {
    if (m == _mode) return;
    stopReplay();
    _mode = m;
    _scores.clear();
    _warnHistory.clear();
    _current = m == AnomalyFeedMode.device ? device.value : null;
    notifyListeners();
  }

  void _onDevice() {
    if (_mode != AnomalyFeedMode.device) return;
    final s = device.value;
    if (s == null) return;
    _push(s);
  }

  /// Starts the SIM replay at [framesPerTick] frames per [period] (1 frame = 1 s of data).
  void startReplay({Duration period = const Duration(seconds: 1), int framesPerTick = 1}) {
    setMode(AnomalyFeedMode.simReplay);
    _timer?.cancel();
    _timer = Timer.periodic(period, (_) {
      for (var k = 0; k < framesPerTick; k++) {
        step();
      }
    });
    notifyListeners();
  }

  void stopReplay() {
    _timer?.cancel();
    _timer = null;
    notifyListeners();
  }

  /// Advances the replay by one frame (also used by tests).
  void step() {
    if (_pos == 0 || simReplayClipStarts.contains(_pos)) _run = 0;
    final cls = AnomalyClass.fromId(simReplayClass[_pos]);
    final flags = simReplayFlags[_pos];
    final anomalous = simReplayAnomalous[_pos] == 1; // detector decision (ML or any rule)
    _run = anomalous ? _run + 1 : 0;
    final warn = _run >= simReplayNConsec;
    if (_run == simReplayNConsec) _warnings++;
    _push(AnomalyStatus(
      source: 'SIM',
      model: simReplayModelVersion,
      labels: const [anomalyModelLabel, 'SIMULATED'],
      score: simReplayScoreMilli[_pos] / 1000.0,
      anomalyClass: cls,
      flags: anomalyFlagsFromBits(flags),
      warn: warn,
      consecutive: _run,
      frames: _pos + 1,
      simExpected: AnomalyClass.fromId(simReplayLabel[_pos]),
    ));
    _pos = (_pos + 1) % simReplayScoreMilli.length;
  }

  void _push(AnomalyStatus s) {
    _current = s;
    _scores.add(s.score);
    _warnHistory.add(s.warn);
    while (_scores.length > historyLength) {
      _scores.removeAt(0);
      _warnHistory.removeAt(0);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    device.removeListener(_onDevice);
    super.dispose();
  }
}
