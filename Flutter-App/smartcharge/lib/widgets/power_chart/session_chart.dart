import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/charging_session.dart';
import 'series_painter.dart';

/// Power curve for a whole session, drawn in on first display.
class SessionChart extends StatelessWidget {
  const SessionChart({super.key, required this.samples, required this.start, required this.end, this.height = 160, this.color});

  final List<PowerSample> samples;
  final DateTime start;
  final DateTime end;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (samples.length < 2) {
      return SizedBox(
        height: height,
        child: Center(child: Text(context.trs('Power curve not available'), style: Theme.of(context).textTheme.bodySmall)),
      );
    }
    final peak = samples.map((s) => s.watts).reduce(math.max) / 1000;
    final yMax = niceCeil(math.max(peak * 1.15, 1));
    final x0 = start.millisecondsSinceEpoch.toDouble();
    final x1 = math.max(end.millisecondsSinceEpoch.toDouble(), x0 + 60000);
    final mid = DateTime.fromMillisecondsSinceEpoch(((x0 + x1) / 2).round());
    return Semantics(
      label: 'Power over the session, peak ${peak.toStringAsFixed(2)} kilowatts',
      child: SizedBox(
        height: height,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: Motion.slow * 2,
          curve: Motion.emphasized,
          builder: (context, reveal, _) {
            final cutoff = x0 + (x1 - x0) * reveal;
            return CustomPaint(
              size: Size.infinite,
              painter: SeriesPainter(
                points: [
                  for (final s in samples)
                    if (s.time.millisecondsSinceEpoch <= cutoff)
                      (x: s.time.millisecondsSinceEpoch.toDouble(), y: s.watts / 1000),
                ],
                xMin: x0,
                xMax: x1,
                yMin: 0,
                yMax: yMax,
                style: ChartStyle(line: color ?? p.accent, grid: p.chartGrid, label: p.textTertiary, background: p.surface),
                yLabel: (v) => '${v.toStringAsFixed(v < 10 ? 1 : 0)} kW',
                xLabels: [(0, Fmt.time(start)), (0.5, Fmt.time(mid)), (1, Fmt.time(end))],
              ),
            );
          },
        ),
      ),
    );
  }
}
