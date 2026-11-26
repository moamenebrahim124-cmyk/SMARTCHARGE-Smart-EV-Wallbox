import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../state/measurement_history.dart';
import '../common/segmented_tabs.dart';
import '../common/status_presentation.dart';
import '../common/surfaces.dart';
import '../status_chip/status_chip.dart';
import 'series_painter.dart';

/// Real-time trace fed by [MeasurementHistory] (mock or ESP32 — the chart
/// doesn't know or care). Time scrolls continuously at display refresh
/// rate with a small fixed latency, so ~2 Hz telemetry slides in smoothly
/// instead of stepping. Axis rescaling is eased to avoid jumps.
class LiveChartCard extends StatefulWidget {
  const LiveChartCard({super.key, required this.history, required this.live, this.window = const Duration(minutes: 2)});

  final MeasurementHistory history;
  final bool live;
  final Duration window;

  @override
  State<LiveChartCard> createState() => _LiveChartCardState();
}

class _LiveChartCardState extends State<LiveChartCard> with SingleTickerProviderStateMixin {
  static const _latency = Duration(milliseconds: 1100);

  ChartMetric _metric = ChartMetric.power;
  late final Ticker _ticker = createTicker((_) => _frame.value++);
  final _frame = ValueNotifier<int>(0);
  double? _yMin, _yMax;
  double? _cursorMs;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(LiveChartCard old) {
    super.didUpdateWidget(old);
    _syncTicker();
  }

  void _syncTicker() {
    if (widget.live && !_ticker.isActive) _ticker.start();
    if (!widget.live && _ticker.isActive) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _selectMetric(ChartMetric m) => setState(() {
        _metric = m;
        _yMin = _yMax = null; // snap instead of easing across units
      });

  (double, double) _targetRange(List<double> ys) {
    if (ys.isEmpty) return (0, 1);
    final lo = ys.reduce(math.min), hi = ys.reduce(math.max);
    switch (_metric) {
      case ChartMetric.power:
        return (0, niceCeil(math.max(hi * 1.15, 1)));
      case ChartMetric.current:
        return (0, niceCeil(math.max(hi * 1.15, 5)));
      case ChartMetric.voltage:
        final mid = (lo + hi) / 2;
        final half = math.max((hi - lo) / 2 + 1.5, 4.0);
        return ((mid - half).floorToDouble(), (mid + half).ceilToDouble());
      case ChartMetric.energy:
        final span = math.max(hi - lo, 0.05);
        return (math.max(0, lo - span * 0.1), hi + span * 0.15);
    }
  }

  String _fmtAxis(double v) => switch (_metric) {
        ChartMetric.power => v.toStringAsFixed(v < 10 ? 1 : 0),
        ChartMetric.voltage => v.toStringAsFixed(0),
        ChartMetric.current => v.toStringAsFixed(v < 10 ? 1 : 0),
        ChartMetric.energy => v.toStringAsFixed(2),
      };

  int get _digits => switch (_metric) {
        ChartMetric.power => 2,
        ChartMetric.voltage => 1,
        ChartMetric.current => 1,
        ChartMetric.energy => 3,
      };

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: Space.xs),
            child: Row(
              children: [
                Expanded(
                  child: AnimatedBuilder(
                    animation: widget.history,
                    builder: (context, _) => _Readout(
                      metric: _metric,
                      history: widget.history,
                      cursorMs: _cursorMs,
                      digits: _digits,
                    ),
                  ),
                ),
                StatusChip(
                  label: widget.live ? 'Live' : 'Paused',
                  tone: widget.live ? _toneLive : _tonePaused,
                  shape: widget.live ? IndicatorShape.filled : IndicatorShape.hollow,
                  dense: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: Space.lg),
          Padding(
            padding: const EdgeInsets.only(right: Space.xs),
            child: SegmentedTabs<ChartMetric>(
              values: ChartMetric.values,
              selected: _metric,
              label: (m) => m.label,
              onChanged: _selectMetric,
            ),
          ),
          const SizedBox(height: Space.lg),
          SizedBox(
            height: 170,
            child: LayoutBuilder(builder: (context, box) {
              return GestureDetector(
                onHorizontalDragStart: (d) => _scrub(d.localPosition.dx, box.maxWidth),
                onHorizontalDragUpdate: (d) => _scrub(d.localPosition.dx, box.maxWidth),
                onHorizontalDragEnd: (_) => setState(() => _cursorMs = null),
                onHorizontalDragCancel: () => setState(() => _cursorMs = null),
                child: AnimatedBuilder(
                  animation: Listenable.merge([_frame, widget.history]),
                  builder: (context, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _buildPainter(p),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  static const _toneLive = Tone.positive;
  static const _tonePaused = Tone.neutral;

  (double, double) get _xWindow {
    final latest = widget.history.latest?.timestamp;
    final now = widget.live ? DateTime.now().subtract(_latency) : (latest ?? DateTime.now());
    final xMax = now.millisecondsSinceEpoch.toDouble();
    return (xMax - widget.window.inMilliseconds, xMax);
  }

  void _scrub(double dx, double width) {
    final plotW = width - SeriesPainter.labelGutter;
    final f = (dx / plotW).clamp(0.0, 1.0);
    final (x0, x1) = _xWindow;
    setState(() => _cursorMs = x0 + (x1 - x0) * f);
  }

  SeriesPainter _buildPainter(AppPalette p) {
    final (xMin, xMax) = _xWindow;
    final pts = <ChartPoint>[];
    final ys = <double>[];
    for (final m in widget.history.samples) {
      final x = m.timestamp.millisecondsSinceEpoch.toDouble();
      if (x < xMin - 2000) continue;
      final y = _metric.of(m);
      pts.add((x: x, y: y));
      if (y != null && x >= xMin) ys.add(y);
    }
    final (tLo, tHi) = _targetRange(ys);
    // Ease the axis toward the target range.
    _yMin = _yMin == null ? tLo : _yMin! + (tLo - _yMin!) * 0.12;
    _yMax = _yMax == null ? tHi : _yMax! + (tHi - _yMax!) * 0.12;
    final span = widget.window.inSeconds;
    return SeriesPainter(
      points: pts,
      xMin: xMin,
      xMax: xMax,
      yMin: _yMin!,
      yMax: math.max(_yMax!, _yMin! + 1e-6),
      style: ChartStyle(line: p.accent, grid: p.chartGrid, label: p.textTertiary, background: p.surface),
      yLabel: _fmtAxis,
      xLabels: [(0, '-${span ~/ 60}m'), (0.5, '-${span ~/ 120}m'), (1, 'now')],
      showHead: widget.live,
      cursorX: _cursorMs,
    );
  }
}

class _Readout extends StatelessWidget {
  const _Readout({required this.metric, required this.history, required this.cursorMs, required this.digits});

  final ChartMetric metric;
  final MeasurementHistory history;
  final double? cursorMs;
  final int digits;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    double? v;
    String caption;
    if (cursorMs != null && !history.isEmpty) {
      final m = history.samples.reduce((a, b) =>
          (a.timestamp.millisecondsSinceEpoch - cursorMs!).abs() < (b.timestamp.millisecondsSinceEpoch - cursorMs!).abs() ? a : b);
      v = metric.of(m);
      caption = 'AT ${Fmt.timeSeconds(m.timestamp)}';
    } else {
      final latest = history.latest;
      v = latest == null ? null : metric.of(latest);
      caption = '${metric.label.toUpperCase()} · LAST 2 MIN';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(caption, style: AppType.overline(p)),
        const SizedBox(height: 6),
        ValueUnit(value: Fmt.fixed(v, digits), unit: metric.unit, style: AppType.valueMedium(p)),
      ],
    );
  }
}
