import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';

/// Minimal front view of the physical wallbox: enclosure, TFT window and
/// a status light ring whose color mirrors the real device state.
class WallboxGlyph extends StatefulWidget {
  const WallboxGlyph({super.key, required this.light, this.breathing = true, this.width = 132});

  final Color light;
  final bool breathing;
  final double width;

  @override
  State<WallboxGlyph> createState() => _WallboxGlyphState();
}

class _WallboxGlyphState extends State<WallboxGlyph> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));

  @override
  void initState() {
    super.initState();
    if (widget.breathing) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(WallboxGlyph old) {
    super.didUpdateWidget(old);
    if (widget.breathing && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.breathing && _c.isAnimating) _c.animateTo(1);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ExcludeSemantics(
      child: SizedBox(
        width: widget.width,
        height: widget.width * 1.45,
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: widget.light),
          duration: const Duration(milliseconds: 450),
          builder: (context, light, _) => CustomPaint(
            painter: _GlyphPainter(_c, light ?? widget.light, p),
          ),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.anim, this.light, this.p) : super(repaint: anim);

  final Animation<double> anim;
  final Color light;
  final AppPalette p;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final body = Rect.fromLTWH(0, 0, w, w * 1.28);
    final rr = RRect.fromRectAndRadius(body, Radius.circular(w * 0.2));
    final glow = 0.55 + 0.45 * Curves.easeInOut.transform(anim.value);

    // Ambient glow on the wall.
    canvas.drawRRect(rr.inflate(6), Paint()
      ..color = light.withValues(alpha: 0.10 * glow)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26));

    // Enclosure.
    canvas.drawRRect(rr, Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [p.surfaceRaised, p.surface],
      ).createShader(body));
    canvas.drawRRect(rr, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = p.borderStrong);

    // TFT window.
    final screen = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.22, w * 0.16, w * 0.56, w * 0.34),
      Radius.circular(w * 0.05),
    );
    canvas.drawRRect(screen, Paint()..color = p.surfaceSunken);
    canvas.drawRRect(screen, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = p.border);
    // Screen content hint: two lines.
    final line = Paint()
      ..color = light.withValues(alpha: 0.7)
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(w * 0.31, w * 0.29), Offset(w * 0.55, w * 0.29), line);
    canvas.drawLine(Offset(w * 0.31, w * 0.37), Offset(w * 0.45, w * 0.37), line..color = p.textTertiary);

    // Status ring light.
    final c = Offset(w / 2, w * 0.86);
    final r = w * 0.17;
    canvas.drawCircle(c, r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..color = light.withValues(alpha: 0.35 * glow)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    canvas.drawCircle(c, r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..color = light.withValues(alpha: 0.6 + 0.4 * glow));
    // RFID glyph inside ring.
    for (var k = 0; k < 3; k++) {
      canvas.drawArc(
        Rect.fromCircle(center: c.translate(-r * 0.25, 0), radius: r * (0.25 + k * 0.2)),
        -math.pi / 4,
        math.pi / 2,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..color = p.textSecondary,
      );
    }

    // Cable.
    final cable = Path()
      ..moveTo(w * 0.5, body.bottom)
      ..cubicTo(w * 0.5, body.bottom + w * 0.12, w * 0.78, body.bottom + w * 0.05, w * 0.8, size.height);
    canvas.drawPath(cable, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..color = p.borderStrong);
  }

  @override
  bool shouldRepaint(_GlyphPainter o) => o.light != light || o.p != p;
}
