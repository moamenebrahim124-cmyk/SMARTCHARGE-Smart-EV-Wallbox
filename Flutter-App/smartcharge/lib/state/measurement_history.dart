import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models/electrical_measurements.dart';

enum ChartMetric {
  power('Power', 'kW'),
  voltage('Voltage', 'V'),
  current('Current', 'A'),
  energy('Energy', 'kWh');

  const ChartMetric(this.label, this.unit);
  final String label;
  final String unit;

  /// Value in display units, or null if the wallbox did not provide it.
  double? of(ElectricalMeasurements m) => switch (this) {
        ChartMetric.power => m.power == null ? null : m.power! / 1000,
        ChartMetric.voltage => m.voltage,
        ChartMetric.current => m.current,
        ChartMetric.energy => m.energy == null ? null : m.energy! / 1000,
      };
}

/// Rolling window of recent measurements for live charts.
/// Chart widgets listen to this, not to the whole controller.
class MeasurementHistory extends ChangeNotifier {
  MeasurementHistory({this.window = const Duration(minutes: 5)});

  final Duration window;
  final ListQueue<ElectricalMeasurements> _samples = ListQueue();

  Iterable<ElectricalMeasurements> get samples => _samples;
  bool get isEmpty => _samples.isEmpty;
  ElectricalMeasurements? get latest => _samples.isEmpty ? null : _samples.last;

  void add(ElectricalMeasurements m) {
    if (_samples.isNotEmpty && !m.timestamp.isAfter(_samples.last.timestamp)) return;
    _samples.addLast(m);
    final cutoff = m.timestamp.subtract(window + const Duration(seconds: 10));
    while (_samples.isNotEmpty && _samples.first.timestamp.isBefore(cutoff)) {
      _samples.removeFirst();
    }
    notifyListeners();
  }

  void clear() {
    _samples.clear();
    notifyListeners();
  }
}
