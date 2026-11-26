import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';

/// Top-down electric car drawn in vector form (no bitmap asset, crisp at any
/// size, themable). Optionally shows a charge level as a fill rising from the
/// rear with a glowing level line.
///
/// [fraction] is only drawn when the caller has a real basis for it (an
/// estimate from user-entered data or progress toward an energy target); with
/// `null` no level is shown. [charging] animates a subtle sweep.
class TopDownCar extends StatefulWidget {
  const TopDownCar({super.key, required this.width, this.fraction, this.charging = false, this.color});

  final double width;
  final double? fraction;
  final bool charging;

  /// Accent of the charge fill (defaults to a teal between accent and positive).
  final Color? color;

  static const aspect = 2.05; // length / width

  @override
  State<TopDownCar> createState() => _TopDownCarState();
}

class _TopDownCarState extends State<TopDownCar> with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(TopDownCar old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final animate = widget.charging && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (animate && !_sweep.isAnimating) {
      _sweep.repeat();
    } else if (!animate && _sweep.isAnimating) {
      _sweep.stop();
      _sweep.value = 0;
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  Widget _paint(double? fraction, Color teal) => AnimatedBuilder(
        animation: _sweep,
        builder: (context, _) => CustomPaint(
          painter: _CarPainter(
            fraction: fraction,
            sweep: widget.charging ? _sweep.value : null,
            teal: teal,
            dark: Theme.of(context).brightness == Brightness.dark,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final teal = widget.color ?? Color.lerp(p.accent, p.positive, 0.55)!;
    final h = widget.width * TopDownCar.aspect;
    return RepaintBoundary(
      child: SizedBox(
        // Room for the level line and mirrors that extend beyond the body.
        width: widget.width * 1.6,
        height: h,
        child: widget.fraction == null
            ? _paint(null, teal)
            : TweenAnimationBuilder<double>(
                tween: Tween(end: widget.fraction!.clamp(0.0, 1.0)),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeOutCubic,
                builder: (context, f, _) => _paint(f, teal),
              ),
      ),
    );
  }
}

class _CarPainter extends CustomPainter {
  _CarPainter({required this.fraction, required this.sweep, required this.teal, required this.dark});

  final double? fraction;
  final double? sweep;
  final Color teal;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 1.6; // car body width
    final h = size.height;
    final ox = (size.width - w) / 2;
    canvas.save();
    canvas.translate(ox, 0);

    final body = _bodyPath(w, h);

    // Ground shadow.
    canvas.drawPath(
      body.shift(Offset(0, h * 0.012)),
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.55 : 0.25)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, w * 0.08),
    );

    // Wheels (peek out from under the body).
    final tyre = Paint()..color = const Color(0xFF0B0E12);
    for (final y in [0.155, 0.705]) {
      for (final x in [-0.035, 0.905]) {
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * x, h * y, w * 0.13, h * 0.13), Radius.circular(w * 0.04)), tyre);
      }
    }
    // Mirrors.
    final mirror = Paint()..color = const Color(0xFF1C232B);
    canvas.drawOval(Rect.fromCenter(center: Offset(-w * 0.04, h * 0.305), width: w * 0.16, height: h * 0.035), mirror);
    canvas.drawOval(Rect.fromCenter(center: Offset(w * 1.04, h * 0.305), width: w * 0.16, height: h * 0.035), mirror);

    // Body paint: metallic gradient, lighter along the spine.
    canvas.drawPath(
      body,
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, 0), Offset(w, 0), const [
          Color(0xFF161C23),
          Color(0xFF3A4652),
          Color(0xFF4A5764),
          Color(0xFF3A4652),
          Color(0xFF161C23),
        ], const [0.0, 0.28, 0.5, 0.72, 1.0]),
    );

    // Glass: windshield, panoramic roof, rear window.
    final glass = Paint()
      ..shader = ui.Gradient.linear(Offset(0, h * 0.25), Offset(0, h * 0.82), const [Color(0xFF0E151C), Color(0xFF06090D)]);
    canvas.drawPath(_quad(w, h, 0.13, 0.87, 0.255, 0.20, 0.80, 0.385), glass);
    canvas.drawRRect(RRect.fromLTRBR(w * 0.205, h * 0.40, w * 0.795, h * 0.665, Radius.circular(w * 0.08)), glass);
    canvas.drawPath(_quad(w, h, 0.21, 0.79, 0.685, 0.27, 0.73, 0.79), glass);
    // Glass reflections.
    final glint = Paint()
      ..color = Colors.white.withValues(alpha: 0.07)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.012;
    canvas.drawLine(Offset(w * 0.30, h * 0.27), Offset(w * 0.26, h * 0.37), glint);
    canvas.drawLine(Offset(w * 0.30, h * 0.42), Offset(w * 0.30, h * 0.64), glint);

    // Hood creases.
    final crease = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawLine(Offset(w * 0.32, h * 0.06), Offset(w * 0.27, h * 0.24), crease);
    canvas.drawLine(Offset(w * 0.68, h * 0.06), Offset(w * 0.73, h * 0.24), crease);

    // Charge fill, clipped to the body, rising from the rear.
    final f = fraction;
    if (f != null && f > 0) {
      final top = h * (1 - f);
      canvas.save();
      canvas.clipPath(body);
      canvas.drawRect(
        Rect.fromLTRB(0, top, w, h),
        Paint()
          ..shader = ui.Gradient.linear(Offset(0, top), Offset(0, h), [
            teal.withValues(alpha: 0.62),
            teal.withValues(alpha: 0.30),
            teal.withValues(alpha: 0.18),
          ], const [0.0, 0.35, 1.0]),
      );
      // Moving sheen inside the fill while charging.
      final s = sweep;
      if (s != null) {
        final y = h - (h - top) * s;
        canvas.drawRect(
          Rect.fromLTRB(0, y - h * 0.05, w, y + h * 0.05),
          Paint()
            ..shader = ui.Gradient.linear(Offset(0, y - h * 0.05), Offset(0, y + h * 0.05), [
              teal.withValues(alpha: 0),
              teal.withValues(alpha: 0.22),
              teal.withValues(alpha: 0),
            ], const [0.0, 0.5, 1.0]),
        );
      }
      canvas.restore();
      _levelLine(canvas, w, top);
    } else if (sweep != null) {
      // No level basis: a scanning line only signals that charging is active.
      final y = h * (0.12 + 0.76 * (0.5 - 0.5 * math.cos(sweep! * 2 * math.pi)));
      canvas.save();
      canvas.clipPath(body);
      canvas.drawRect(
        Rect.fromLTRB(0, y - 1, w, y + 1),
        Paint()..color = teal.withValues(alpha: 0.55),
      );
      canvas.restore();
    }

    // Lights.
    final led = Paint()
      ..color = dark ? const Color(0xFFDDF8FF) : const Color(0xFFBEEFFF)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = h * 0.009;
    canvas.drawLine(Offset(w * 0.14, h * 0.045), Offset(w * 0.36, h * 0.025), led);
    canvas.drawLine(Offset(w * 0.86, h * 0.045), Offset(w * 0.64, h * 0.025), led);
    canvas.drawLine(
      Offset(w * 0.16, h * 0.972),
      Offset(w * 0.84, h * 0.972),
      Paint()
        ..color = const Color(0xFFE5484D)
        ..strokeWidth = h * 0.008
        ..strokeCap = StrokeCap.round,
    );
    // Rim light on the body edge.
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.10),
    );
    canvas.restore();
  }

  void _levelLine(Canvas canvas, double w, double y) {
    final x0 = -w * 0.28;
    final x1 = w * 1.28;
    canvas.drawLine(
      Offset(x0, y),
      Offset(x1, y),
      Paint()
        ..color = teal.withValues(alpha: 0.7)
        ..strokeWidth = 6
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawLine(
      Offset(x0, y),
      Offset(x1, y),
      Paint()
        ..shader = ui.Gradient.linear(Offset(x0, y), Offset(x1, y), [
          teal.withValues(alpha: 0),
          teal,
          Colors.white,
          teal,
          teal.withValues(alpha: 0),
        ], const [0.0, 0.2, 0.5, 0.8, 1.0])
        ..strokeWidth = 2,
    );
  }

  static Path _bodyPath(double w, double h) {
    final cx = w / 2;
    return Path()
      ..moveTo(cx, 0)
      ..cubicTo(w * 0.84, 0, w * 0.97, h * 0.025, w * 0.985, h * 0.11)
      ..cubicTo(w * 1.0, h * 0.24, w * 0.955, h * 0.36, w * 0.955, h * 0.5)
      ..cubicTo(w * 0.955, h * 0.66, w * 1.0, h * 0.76, w * 0.985, h * 0.88)
      ..cubicTo(w * 0.97, h * 0.975, w * 0.82, h * 1.0, cx, h * 1.0)
      ..cubicTo(w * 0.18, h * 1.0, w * 0.03, h * 0.975, w * 0.015, h * 0.88)
      ..cubicTo(0, h * 0.76, w * 0.045, h * 0.66, w * 0.045, h * 0.5)
      ..cubicTo(w * 0.045, h * 0.36, 0, h * 0.24, w * 0.015, h * 0.11)
      ..cubicTo(w * 0.03, h * 0.025, w * 0.16, 0, cx, 0)
      ..close();
  }

  /// Trapezoid: top edge x0..x1 at y0, bottom edge x2..x3 at y1 (fractions).
  static Path _quad(double w, double h, double x0, double x1, double y0, double x2, double x3, double y1) => Path()
    ..moveTo(w * x0, h * y0)
    ..quadraticBezierTo(w * 0.5, h * (y0 - 0.02), w * x1, h * y0)
    ..lineTo(w * x3, h * y1)
    ..quadraticBezierTo(w * 0.5, h * (y1 + 0.012), w * x2, h * y1)
    ..close();

  @override
  bool shouldRepaint(_CarPainter old) =>
      old.fraction != fraction || old.sweep != sweep || old.teal != teal || old.dark != dark;
}
