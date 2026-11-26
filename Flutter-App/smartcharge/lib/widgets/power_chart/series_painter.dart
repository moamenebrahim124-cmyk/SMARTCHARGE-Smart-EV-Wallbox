import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// One chart point. [x] is milliseconds since epoch, [y] in display units;
/// y == null marks a gap (sensor unavailable) and breaks the line.
typedef ChartPoint = ({double x, double? y});

/// Visual config shared by the live and session charts.
@immutable
class ChartStyle {
  const ChartStyle({
    required this.line,
    required this.grid,
    required this.label,
    required this.background,
    this.strokeWidth = 2,
  });
  final Color line;
  final Color grid;
  final Color label;
  final Color background;
  final double strokeWidth;
}

/// Rounds an axis maximum up to a "nice" value (1, 2, 2.5, 5 × 10ⁿ).
double niceCeil(double v) {
  if (v <= 0) return 1;
  final exp = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  final f = v / exp;
  final nf = f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10;
  return nf * exp;
}

/// Draws gridlines, labelled y-axis, smoothed line, area fill and an
/// optional highlighted point. Pure painting; callers decide the window.
class SeriesPainter extends CustomPainter {
  SeriesPainter({
    required this.points,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
    required this.style,
    required this.yLabel,
    this.xLabels = const [],
    this.showHead = false,
    this.cursorX,
    super.repaint,
  });

  final List<ChartPoint> points;
  final double xMin, xMax, yMin, yMax;
  final ChartStyle style;
  final String Function(double y) yLabel;

  /// (fraction 0..1 along x, text)
  final List<(double, String)> xLabels;
  final bool showHead;
  final double? cursorX;

  static const double labelGutter = 40;
  static const double bottomGutter = 18;

  Rect plotRect(Size size) => Rect.fromLTRB(0, 6, size.width - labelGutter, size.height - bottomGutter);

  @override
  void paint(Canvas canvas, Size size) {
    final plot = plotRect(size);
    final labelStyle = TextStyle(color: style.label, fontSize: 10, fontFeatures: const [ui.FontFeature.tabularFigures()]);

    // Horizontal grid + y labels (4 divisions).
    final gridPaint = Paint()
      ..color = style.grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = plot.bottom - plot.height * i / 4;
      _dashed(canvas, Offset(plot.left, y), Offset(plot.right, y), gridPaint, dash: i == 0 ? 0 : 3);
      if (i.isEven) {
        final v = yMin + (yMax - yMin) * i / 4;
        _text(canvas, yLabel(v), Offset(plot.right + 8, y - 6), labelStyle);
      }
    }
    for (final (f, t) in xLabels) {
      final x = plot.left + plot.width * f;
      final tp = _layout(t, labelStyle);
      final dx = (x - tp.width / 2).clamp(plot.left, plot.right - tp.width);
      tp.paint(canvas, Offset(dx, plot.bottom + 5));
    }

    Offset map(double x, double y) => Offset(
          plot.left + (x - xMin) / (xMax - xMin) * plot.width,
          plot.bottom - ((y - yMin) / (yMax - yMin)).clamp(-0.05, 1.05) * plot.height,
        );

    // Split into continuous segments.
    final segments = <List<Offset>>[];
    var current = <Offset>[];
    for (final p in points) {
      if (p.y == null) {
        if (current.isNotEmpty) segments.add(current);
        current = <Offset>[];
      } else {
        current.add(map(p.x, p.y!));
      }
    }
    if (current.isNotEmpty) segments.add(current);

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(plot.left, 0, plot.right, plot.bottom + 1));
    for (final seg in segments) {
      if (seg.length < 2) continue;
      final line = _smooth(seg);
      final area = Path.from(line)
        ..lineTo(seg.last.dx, plot.bottom)
        ..lineTo(seg.first.dx, plot.bottom)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [style.line.withValues(alpha: 0.22), style.line.withValues(alpha: 0)],
          ).createShader(plot),
      );
      canvas.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = style.strokeWidth
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = style.line,
      );
    }
    canvas.restore();

    if (showHead && segments.isNotEmpty && segments.last.isNotEmpty) {
      final h = segments.last.last;
      if (h.dx >= plot.left && h.dx <= plot.right + 1) {
        canvas.drawCircle(h, 7, Paint()..color = style.line.withValues(alpha: 0.25));
        canvas.drawCircle(h, 3.5, Paint()..color = style.line);
      }
    }

    final cx = cursorX;
    if (cx != null) {
      final x = plot.left + (cx - xMin) / (xMax - xMin) * plot.width;
      canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), Paint()
        ..color = style.label
        ..strokeWidth = 1);
    }
  }

  /// Monotone-ish Catmull-Rom smoothing (tension reduced to avoid overshoot).
  Path _smooth(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    const t = 0.18;
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = i == 0 ? pts[i] : pts[i - 1];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = i + 2 < pts.length ? pts[i + 2] : p2;
      final c1 = p1 + (p2 - p0) * t;
      final c2 = p2 - (p3 - p1) * t;
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }
    return path;
  }

  void _dashed(Canvas c, Offset a, Offset b, Paint p, {double dash = 3}) {
    if (dash == 0) {
      c.drawLine(a, b, p);
      return;
    }
    final len = (b - a).distance;
    final dir = (b - a) / len;
    for (double d = 0; d < len; d += dash * 2) {
      c.drawLine(a + dir * d, a + dir * math.min(d + dash, len), p);
    }
  }

  TextPainter _layout(String s, TextStyle st) =>
      TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr)..layout();

  void _text(Canvas c, String s, Offset o, TextStyle st) => _layout(s, st).paint(c, o);

  @override
  bool shouldRepaint(SeriesPainter o) => true;
}
