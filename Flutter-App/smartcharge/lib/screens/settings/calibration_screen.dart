import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../screens/simulator/simulation_banner.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';

/// Sensor & calibration: the active EV current-sensor model and scale, the
/// per-channel state reported by the wallbox (2026-11-17: per-sensor validity,
/// pin statistics, calibration provenance, thresholds) and what limits
/// accuracy. Calibration itself is done on the bench with the guarded serial
/// `cal` commands against reference meters (Delivery/07_Sensor_Calibration_Guide.md).
class CalibrationScreen extends StatelessWidget {
  const CalibrationScreen({
    super.key,
    required this.ctModel,
    required this.currentCalibrated,
    this.sensors,
    this.simulation = false,
  });

  /// Show the simulation banner (app in Simulator mode).
  final bool simulation;

  /// Model reported by the wallbox (null = not connected → the fitted default).
  final CtModel? ctModel;

  /// From telemetry: false = nominal scale (UNCALIBRATED).
  final bool currentCalibrated;

  /// Per-channel detail (firmware ≥ 1.6.0); null = not connected / older firmware.
  final SensorReport? sensors;

  static String _calText(CalProvenance c) => switch (c) {
        CalProvenance.reference => 'Reference (guarded `cal` command)',
        CalProvenance.referenceUnverified => 'Reference factor from older firmware — PENDING PHYSICAL VERIFICATION',
        CalProvenance.nominal => 'Nominal sensor rating (uncalibrated)',
        CalProvenance.none => 'Not calibrated',
        CalProvenance.simulated => 'Simulated sensor',
        CalProvenance.unknown => 'Not reported',
      };

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final m = ctModel ?? CtModel.fitted;
    final text = Theme.of(context).textTheme;
    final v = sensors?.voltage, i = sensors?.current;
    Widget row(String k, String val) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 150, child: Text(k, style: text.bodySmall)),
              Expanded(child: Text(val, style: text.bodyMedium)),
            ],
          ),
        );
    String mv(double? x) => x == null ? '—' : '${x.toStringAsFixed(0)} mV';
    List<Widget> pinRows(SensorChannelInfo c, String unit) => [
          row('State', '${c.state.wire} — ${c.state.labelEn}${c.fault ? ' · FAULT RAISED' : ''}'),
          row('Pin min / max / mean', '${mv(c.minMv)} / ${mv(c.maxMv)} / ${mv(c.meanMv)}'),
          row(
            'Pin AC RMS',
            c.acRmsMv == null
                ? '—'
                : '${c.acRmsMv!.toStringAsFixed(2)} mV → ${c.acValue?.toStringAsFixed(unit == 'V' ? 1 : 2) ?? '—'} $unit',
          ),
          row('Factor', c.factor == null ? '—' : '${c.factor!.toStringAsFixed(3)} $unit per V RMS at the pin'),
          row('Calibration', _calText(c.calibration)),
        ];
    final v16 = 16 / m.ampsPerVolt, v20 = 20 / m.ampsPerVolt;
    final cutoff = i?.noiseCutoffA;
    final iCal = i?.calibration;
    final iBadge = iCal == null
        ? (currentCalibrated ? 'CALIBRATED' : context.trs('UNCALIBRATED'))
        : (iCal.verified ? 'CALIBRATED' : (iCal == CalProvenance.simulated ? context.trs('SIMULATED') : context.trs('UNCALIBRATED')));
    return Scaffold(
      appBar: AppBar(title: Text(context.trs('Sensor & calibration'))),
      body: SimulationBannerBody(
        show: simulation,
        child: ListView(
          padding: const EdgeInsets.all(Space.gutter),
          children: [
            AppCard(
              key: const Key('cal-ct-card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(context.trs('EV current sensor (only current sensor in the box)'), style: text.titleSmall)),
                      DataBadge(iBadge, color: iBadge == 'CALIBRATED' ? p.positive : p.warning),
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  row(
                    context.trs('Active model'),
                    '${i?.model ?? m.wire} — ${m.description}${ctModel == null ? ' (default, wallbox not connected)' : ''}',
                  ),
                  row(
                    context.trs('Active scale'),
                    '${(i?.nominalAPerV ?? m.ampsPerVolt).toStringAsFixed(0)} A per V RMS nominal '
                        '(1 V RMS at ${m.ratedA} A)${i?.factor != null ? ' · in use: ${i!.factor!.toStringAsFixed(3)} A/V' : ''}',
                  ),
                  if (i?.model != null && i!.model != CtModel.fitted.wire)
                    row('Note', 'The fitted sensor is ${CtModel.fitted.wire} "100A/1V". Reset on the bench with `cal ct reset`.'),
                  row(context.trs('Burden'), context.trs('Internal — no external burden resistor')),
                  row(context.trs('Input'), context.trs('GPIO34 (ADC1), biased at ~1.65 V (mid-supply)')),
                  row(
                    context.trs('Signal at 16–20 A'),
                    '${v16.toStringAsFixed(2)}–${v20.toStringAsFixed(2)} V RMS '
                        '(${(v16 * 2.828).toStringAsFixed(2)}–${(v20 * 2.828).toStringAsFixed(2)} V peak-to-peak)',
                  ),
                  row(
                    context.trs('Noise cut-off'),
                    cutoff == null
                        ? context.trs('readings below the configured cut-off count as 0 A (NO_LOAD)')
                        : '${cutoff.toStringAsFixed(2)} A (= ${(cutoff / (i?.factor ?? m.ampsPerVolt) * 1000).toStringAsFixed(1)} mV RMS at the pin); below it: NO_LOAD (0 A)',
                  ),
                  row(context.trs('Low current'), '1 A = ${(1000 / m.ampsPerVolt).toStringAsFixed(0)} mV RMS at the pin: accuracy near the noise floor is limited'),
                  if (i != null) ...pinRows(i, 'A'),
                ],
              ),
            ),
            const SizedBox(height: Space.md),
            AppCard(
              key: const Key('cal-v-card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(context.trs('Voltage sensor ZMPT101B (GPIO35)'), style: text.titleSmall)),
                      DataBadge(
                        v == null
                            ? context.trs('NOT CONNECTED')
                            : (v.calibration.verified
                                ? 'CALIBRATED'
                                : (v.calibration == CalProvenance.simulated ? context.trs('SIMULATED') : 'PENDING VERIFICATION')),
                        color: v != null && v.calibration.verified ? p.positive : p.warning,
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  if (v != null) ...pinRows(v, 'V'),
                  if (v?.noAcBelowV != null) row('No-AC threshold', 'below ${v!.noAcBelowV!.toStringAsFixed(0)} V → NO_AC (no supply)'),
                  row(
                    context.trs('Status'),
                    sensors == null
                        ? context.trs('Not reported — wallbox not connected.')
                        : sensors!.voltageCalibrationPending
                            ? context.trs('Voltage calibration is pending: recalibrate with mains connected (no load) against a reference meter.')
                            : context.trs('Calibrated with the guarded command.'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: Space.md),
            AppCard(
              child: Text(
                'There is no house-main current sensor: house power and load management are SIMULATED only. '
                'Bench commands (serial, read-only first): `status`, `meter`, `cal ?`, `cal noise`; then, at the '
                'calibration checkpoint only: `cal v <V_ref / V_pin_rms>` and `cal i1 ref <A>`. The firmware refuses '
                'calibration while the signal clips, the bias midpoint is out of range or the signal is too small.',
                style: text.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
