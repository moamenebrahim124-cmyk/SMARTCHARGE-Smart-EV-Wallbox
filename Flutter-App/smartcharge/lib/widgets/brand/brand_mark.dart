import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/constants/brand.dart';
import '../../core/theme/app_palette.dart';

/// SmartCharge mark: an open energy ring (the same language as the charging
/// ring on the dashboard) around a geometric bolt. The ring gap reads as a
/// socket opening / "power in".
///
/// [draw]  0→1 draws the ring on.
/// [pulse] 0→1 moves an electrical pulse along the ring (null = none).
/// [bolt]  0→1 bolt opacity.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 40, this.draw = 1, this.pulse, this.bolt = 1, this.color});

  final double size;
  final double draw;
  final double? pulse;
  final double bolt;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: '${Brand.displayName} logo',
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: BrandMarkPainter(
            ring: color ?? p.accent,
            boltColor: p.textPrimary,
            draw: draw,
            pulse: pulse,
            bolt: bolt,
          ),
        ),
      ),
    );
  }
}

class BrandMarkPainter extends CustomPainter {
  BrandMarkPainter({required this.ring, required this.boltColor, this.draw = 1, this.pulse, this.bolt = 1});

  final Color ring;
  final Color boltColor;
  final double draw;
  final double? pulse;
  final double bolt;

  static const _start = -20 * math.pi / 180;
  static const _sweep = 310 * math.pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final stroke = s * 0.085;
    final r = s / 2 - stroke;
    final rect = Rect.fromCircle(center: c, radius: r);

    // Ring
    if (draw > 0) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: _start,
          endAngle: _start + _sweep,
          colors: [ring.withValues(alpha: 0.35), ring],
          transform: const GradientRotation(0),
        ).createShader(rect);
      canvas.drawArc(rect, _start, _sweep * draw.clamp(0, 1), false, paint);

      // Terminal node at the arc end.
      if (draw >= 1) {
        final a = _start + _sweep;
        final end = c + Offset(math.cos(a), math.sin(a)) * r;
        canvas.drawCircle(end, stroke * 0.95, Paint()..color = ring);
      }
    }

    // Electrical pulse
    final pl = pulse;
    if (pl != null && pl > 0 && pl < 1) {
      final a = _start + _sweep * pl;
      final pos = c + Offset(math.cos(a), math.sin(a)) * r;
      canvas.drawCircle(pos, stroke * 2.2, Paint()
        ..color = ring.withValues(alpha: 0.45)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 1.4));
      canvas.drawCircle(pos, stroke * 0.7, Paint()..color = Colors.white);
    }

    // Bolt
    if (bolt > 0) {
      final b = Path()
        ..moveTo(0.555, 0.215)
        ..lineTo(0.345, 0.535)
        ..lineTo(0.49, 0.535)
        ..lineTo(0.44, 0.785)
        ..lineTo(0.66, 0.455)
        ..lineTo(0.515, 0.455)
        ..close();
      final m = Matrix4.identity()
        ..translateByDouble(c.dx - s / 2, c.dy - s / 2, 0, 1)
        ..scaleByDouble(s, s, 1, 1);
      canvas.drawPath(
        b.transform(m.storage),
        Paint()..color = boltColor.withValues(alpha: bolt.clamp(0, 1)),
      );
    }
  }

  @override
  bool shouldRepaint(BrandMarkPainter o) =>
      o.draw != draw || o.pulse != pulse || o.bolt != bolt || o.ring != ring || o.boltColor != boltColor;
}

/// "SMARTCHARGE" wordmark: light SMART, bold CHARGE.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.fontSize = 18, this.letterSpacing});

  final double fontSize;
  final double? letterSpacing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ls = letterSpacing ?? fontSize * 0.28;
    const split = 5; // SMART | CHARGE — change with the brand name
    return Text.rich(
      TextSpan(children: [
        TextSpan(
          text: Brand.name.substring(0, split),
          style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w300, letterSpacing: ls, color: p.textPrimary),
        ),
        TextSpan(
          text: Brand.name.substring(split),
          style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w700, letterSpacing: ls, color: p.textPrimary),
        ),
      ]),
      maxLines: 1,
      semanticsLabel: Brand.displayName,
    );
  }
}
