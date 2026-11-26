import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';

enum RfidVisualMode { waiting, verifying, success, denied, preparing }

/// Contactless interaction visual: expanding field rings while waiting,
/// a scanning arc while verifying, and a resolved check / cross.
class RfidVisual extends StatefulWidget {
  const RfidVisual({super.key, required this.mode, this.size = 180});

  final RfidVisualMode mode;
  final double size;

  @override
  State<RfidVisual> createState() => _RfidVisualState();
}

class _RfidVisualState extends State<RfidVisual> with TickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200))..repeat();
  late final AnimationController _resolve = AnimationController(vsync: this, duration: Motion.slow);

  bool get _resolved => widget.mode == RfidVisualMode.success || widget.mode == RfidVisualMode.denied;

  @override
  void initState() {
    super.initState();
    if (_resolved) _resolve.forward();
  }

  @override
  void didUpdateWidget(RfidVisual old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode) {
      if (_resolved) {
        _resolve.forward(from: 0);
      } else {
        _resolve.value = 0;
      }
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    _resolve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = switch (widget.mode) {
      RfidVisualMode.success || RfidVisualMode.preparing => p.positive,
      RfidVisualMode.denied => p.critical,
      _ => p.accent,
    };
    return SizedBox.square(
      dimension: widget.size,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: color),
        duration: Motion.base,
        builder: (context, c, _) => CustomPaint(
          painter: _RfidPainter(
            loop: _loop,
            resolve: _resolve,
            mode: widget.mode,
            color: c ?? color,
            surface: p.surfaceRaised,
            border: p.borderStrong,
            ink: p.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _RfidPainter extends CustomPainter {
  _RfidPainter({
    required this.loop,
    required this.resolve,
    required this.mode,
    required this.color,
    required this.surface,
    required this.border,
    required this.ink,
  }) : super(repaint: Listenable.merge([loop, resolve]));

  final Animation<double> loop;
  final Animation<double> resolve;
  final RfidVisualMode mode;
  final Color color;
  final Color surface;
  final Color border;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final R = size.shortestSide / 2;
    final t = loop.value;

    // Field rings.
    if (mode == RfidVisualMode.waiting) {
      for (var k = 0; k < 3; k++) {
        final phase = (t + k / 3) % 1.0;
        final r = R * (0.42 + 0.56 * phase);
        canvas.drawCircle(c, r, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withValues(alpha: (1 - phase) * 0.5));
      }
    } else {
      canvas.drawCircle(c, R * 0.9, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 0.25));
    }

    // Scanning arc.
    if (mode == RfidVisualMode.verifying || mode == RfidVisualMode.preparing) {
      final rect = Rect.fromCircle(center: c, radius: R * 0.9);
      final a = t * 2 * math.pi * 1.5 - math.pi / 2;
      canvas.drawArc(rect, a, math.pi * 0.5, false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = color);
    }

    // Disc.
    final disc = R * 0.5;
    canvas.drawCircle(c, disc, Paint()..color = Color.alphaBlend(color.withValues(alpha: 0.10), surface));
    canvas.drawCircle(c, disc, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = color.withValues(alpha: 0.5));

    final rv = Curves.easeOutBack.transform(resolve.value.clamp(0.0, 1.0));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = disc * 0.11
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;

    if ((mode == RfidVisualMode.success) && rv > 0) {
      final path = Path()
        ..moveTo(c.dx - disc * 0.38, c.dy + disc * 0.02)
        ..lineTo(c.dx - disc * 0.1, c.dy + disc * 0.3)
        ..lineTo(c.dx + disc * 0.4, c.dy - disc * 0.28);
      _drawPartial(canvas, path, rv, stroke);
    } else if (mode == RfidVisualMode.denied && rv > 0) {
      final s = disc * 0.3;
      final p1 = Path()
        ..moveTo(c.dx - s, c.dy - s)
        ..lineTo(c.dx + s, c.dy + s);
      final p2 = Path()
        ..moveTo(c.dx + s, c.dy - s)
        ..lineTo(c.dx - s, c.dy + s);
      _drawPartial(canvas, p1, rv, stroke);
      _drawPartial(canvas, p2, rv, stroke);
    } else {
      // Contactless glyph: card + three waves.
      final card = RRect.fromRectAndRadius(
        Rect.fromCenter(center: c.translate(-disc * 0.18, 0), width: disc * 0.62, height: disc * 0.86),
        Radius.circular(disc * 0.1),
      );
      canvas.drawRRect(card, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = disc * 0.07
        ..color = ink.withValues(alpha: 0.9));
      for (var k = 0; k < 3; k++) {
        final pulse = mode == RfidVisualMode.waiting ? (0.4 + 0.6 * ((math.sin((t * 2 * math.pi) - k * 0.9) + 1) / 2)) : 1.0;
        final wr = disc * (0.2 + k * 0.14);
        canvas.drawArc(
          Rect.fromCircle(center: c.translate(disc * 0.12, 0), radius: wr),
          -math.pi / 4,
          math.pi / 2,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = disc * 0.07
            ..strokeCap = StrokeCap.round
            ..color = color.withValues(alpha: pulse),
        );
      }
    }
  }

  void _drawPartial(Canvas canvas, Path path, double f, Paint paint) {
    for (final m in path.computeMetrics()) {
      canvas.drawPath(m.extractPath(0, m.length * f.clamp(0.0, 1.0)), paint);
    }
  }

  @override
  bool shouldRepaint(_RfidPainter o) => o.mode != mode || o.color != color;
}
