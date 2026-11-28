import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/constants/brand.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/measurement_card/measurement_tile.dart';

/// Secondary electrical quantities as computed by the ESP32.
/// (Active power and energy are shown more prominently above.)
class MeasurementsGrid extends StatelessWidget {
  const MeasurementsGrid({super.key, required this.controller, required this.live});

  final WallboxController controller;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final limit = controller.status.currentLimitA ?? HardwareSpec.defaultCurrentLimitA;
    final sensors = controller.status.sensors;
    // Per-channel reading kind (F1/F2): never one ambiguous "—" or "0".
    // Older firmware (no per-channel detail): keep the plain RMS qualifier.
    String? qualifierFor(SensorChannelInfo? ch) => live && ch == null ? 'RMS' : switch (readingKindFor(online: live, channel: ch)) {
          ReadingKind.valid => 'RMS',
          ReadingKind.noAc => 'NO AC',
          ReadingKind.noLoad => 'NO LOAD',
          ReadingKind.invalid => 'INVALID',
          ReadingKind.disconnected => 'DISCONNECTED?',
          ReadingKind.offline => 'OFFLINE',
        };
    String unavailableFor(SensorChannelInfo? ch) {
      if (!live) return 'Device offline';
      if (ch == null) return 'No reading';
      if (ch.calibrationRequired) return 'Calibration required';
      return ch.kind == ReadingKind.disconnected
          ? 'Sensor likely disconnected (${ch.state.wire})'
          : 'Sensor reading invalid (${ch.state.wire})';
    }
    return ValueListenableBuilder<ElectricalMeasurements?>(
      valueListenable: controller.measurements,
      builder: (context, m, _) {
        final tiles = [
          MeasurementTile(
            label: context.trs('Voltage'),
            qualifier: qualifierFor(sensors?.voltage),
            value: m?.voltage,
            unavailableText: unavailableFor(sensors?.voltage),
            unit: 'V',
            digits: 1,
            scaleMin: 190,
            scaleMax: 270,
            bandLow: HardwareSpec.voltageLow,
            bandHigh: HardwareSpec.voltageHigh,
            scaleLabels: ('${HardwareSpec.voltageLow.toInt()}', '${HardwareSpec.voltageHigh.toInt()} V'),
          ),
          MeasurementTile(
            label: context.trs('Current'),
            qualifier: qualifierFor(sensors?.current),
            value: m?.current,
            unavailableText: unavailableFor(sensors?.current),
            // "*" = CT factor not yet verified against a reference (hw.currentCal).
            unit: controller.status.currentCalibrated == false ? 'A*' : 'A',
            digits: 2,
            scaleMin: 0,
            scaleMax: HardwareSpec.protectiveDeviceRatingA,
            bandLow: 0,
            bandHigh: limit,
            scaleLabels: ('0', 'limit ${limit.toStringAsFixed(0)} A'),
          ),
          MeasurementTile(
            label: context.trs('Frequency'),
            value: m?.frequency,
            unit: 'Hz',
            digits: 2,
            scaleMin: 49,
            scaleMax: 51,
            bandLow: HardwareSpec.frequencyLow,
            bandHigh: HardwareSpec.frequencyHigh,
            scaleLabels: ('49', '51 Hz'),
          ),
          MeasurementTile(
            label: context.trs('Power factor'),
            value: m?.powerFactor,
            unit: 'PF',
            digits: 3,
            scaleMin: 0,
            scaleMax: 1,
            bandLow: 0.9,
            bandHigh: 1,
            scaleLabels: ('0', '1.0'),
            unavailableText: 'Undefined without load current',
          ),
        ];
        return AnimatedOpacity(
          duration: Motion.base,
          opacity: live ? 1 : 0.55,
          child: LayoutBuilder(builder: (context, box) {
            // 2 columns on phones; 4 on wide screens.
            final cols = box.maxWidth > 640 ? 4 : 2;
            final w = (box.maxWidth - Space.md * (cols - 1)) / cols;
            return Wrap(
              spacing: Space.md,
              runSpacing: Space.md,
              children: [for (final t in tiles) SizedBox(width: w, child: t)],
            );
          }),
        );
      },
    );
  }
}
