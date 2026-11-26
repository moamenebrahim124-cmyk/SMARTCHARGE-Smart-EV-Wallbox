import 'package:flutter/foundation.dart';

/// Classes of the edge-AI anomaly detector (same order/ids as the firmware
/// `anomaly::Class` and edge_ai/training/common.py CLASSES).
enum AnomalyClass {
  normal('normal', 'Normal'),
  currentFluctuation('current_fluctuation', 'Current fluctuation'),
  voltageSagUnderLoad('voltage_sag_under_load', 'Voltage sag under load'),
  overcurrentCreep('overcurrent_creep', 'Overcurrent creep'),
  currentWhileOff('current_while_off', 'Current while OFF'),
  implausibleValues('implausible_values', 'Implausible values'),
  dropoutStale('dropout_stale', 'Missing / stale data'),
  overLimit('over_limit', 'House + EV over limit');

  const AnomalyClass(this.wire, this.label);
  final String wire;
  final String label;

  static AnomalyClass fromWire(String? s) => values.firstWhere((c) => c.wire == s, orElse: () => normal);
  static AnomalyClass fromId(int id) => id >= 0 && id < values.length ? values[id] : normal;
}

/// Rule flag bits (firmware `anomaly::RuleFlag`).
const anomalyFlagNames = <int, String>{
  1 << 0: 'CURRENT_WHILE_OFF',
  1 << 1: 'IMPLAUSIBLE',
  1 << 2: 'DROPOUT_STALE',
  1 << 3: 'OVER_LIMIT',
  1 << 4: 'ABS_OVERCURRENT',
  1 << 5: 'CREEP_RULE',
  1 << 6: 'FLUCT_RULE',
  1 << 7: 'SAG_RULE',
};

List<String> anomalyFlagsFromBits(int bits) => [
      for (final e in anomalyFlagNames.entries)
        if (bits & e.key != 0) e.value,
    ];

/// Provenance label every anomaly view carries.
const anomalyModelLabel = 'MODEL: PUBLIC+SYNTHETIC DATA';

/// One detector output: either the `anomaly` block of REAL ESP32 telemetry or
/// a frame of the SIM replay. Advisory only.
@immutable
class AnomalyStatus {
  const AnomalyStatus({
    required this.source,
    required this.model,
    required this.labels,
    required this.score,
    required this.anomalyClass,
    required this.flags,
    required this.warn,
    this.consecutive = 0,
    this.frames = 0,
    this.autoPause = false,
    this.simExpected,
    this.running = true,
  });

  /// "SIM" (replayed test stream) or "REAL" (live sensors).
  final String source;
  final String model;

  /// Provenance badges, e.g. MODEL: PUBLIC+SYNTHETIC DATA, SIMULATED / UNCALIBRATED.
  final List<String> labels;

  /// ML score relative to the threshold (>= 1 = anomalous); 0 when not scored.
  final double score;
  final AnomalyClass anomalyClass;
  final List<String> flags;
  final bool warn;
  final int consecutive;
  final int frames;
  final bool autoPause;

  /// SIM only: ground-truth label of the replayed frame.
  final AnomalyClass? simExpected;
  final bool running;

  bool get isSim => source == 'SIM';

  /// Parses the firmware telemetry `anomaly` object; null when absent/malformed.
  static AnomalyStatus? fromJson(Object? j) {
    if (j is! Map<String, dynamic>) return null;
    final labels = [for (final l in (j['labels'] as List? ?? const [])) if (l is String) l];
    if (!labels.contains(anomalyModelLabel)) labels.insert(0, anomalyModelLabel);
    final source = j['source'] == 'REAL' ? 'REAL' : 'SIM';
    // A REAL frame is uncalibrated unless the firmware says otherwise — never shown as calibrated by default.
    if (source == 'SIM' && !labels.contains('SIMULATED')) labels.add('SIMULATED');
    return AnomalyStatus(
      source: source,
      model: j['model'] as String? ?? '?',
      labels: List.unmodifiable(labels),
      score: (j['score'] as num?)?.toDouble() ?? 0,
      anomalyClass: AnomalyClass.fromWire(j['class'] as String?),
      flags: List.unmodifiable([for (final f in (j['flags'] as List? ?? const [])) if (f is String) f]),
      warn: j['warn'] == true,
      consecutive: (j['consecutive'] as num?)?.toInt() ?? 0,
      frames: (j['frames'] as num?)?.toInt() ?? 0,
      autoPause: j['autoPause'] == true,
      simExpected: j['simExpected'] is String ? AnomalyClass.fromWire(j['simExpected'] as String) : null,
      running: j['running'] != false,
    );
  }
}
