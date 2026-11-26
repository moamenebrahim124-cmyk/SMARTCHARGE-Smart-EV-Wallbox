import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../common/status_presentation.dart';

/// How the ring behaves. Derived from [DisplayState].
enum RingMode {
  /// Static, arc at zero (available / ready).
  rest,

  /// Energy flowing: arc = load, rotating energy comet, soft pulse.
  flowing,

  /// Waiting on something (connecting, RFID, authenticating): slow sweep.
  seeking,

  /// Warning/fault: full ring in tone color, no motion.
  alert,

  /// Session complete: full, calm ring.
  complete,

  /// No data: dim track only.
  dormant,
}

RingMode ringModeOf(DisplayState s) => switch (s) {
      DisplayState.charging => RingMode.flowing,
      DisplayState.connecting || DisplayState.rfidRequired || DisplayState.authenticating => RingMode.seeking,
      DisplayState.gridOff || DisplayState.fault || DisplayState.commTimeout => RingMode.alert,
      DisplayState.completed => RingMode.complete,
      DisplayState.offline => RingMode.dormant,
      DisplayState.available || DisplayState.readyToCharge || DisplayState.paused => RingMode.rest,
    };

/// Signature visual: circular energy ring around the main power value.
///
/// The arc length represents active power relative to the configured
/// maximum (the ring is a load gauge, not decoration).
class ChargingRing extends StatefulWidget {
  const ChargingRing({
    super.key,
    required this.mode,
    required this.tone,
    required this.loadFraction,
    required this.child,
    this.size = 280,
  });

  final RingMode mode;
  final Color tone;

  /// 0…1 — P / Pmax. Animated between frames.
  final double loadFraction;
  final Widget child;
  final double size;

  @override
  State<ChargingRing> createState() => _ChargingRingState();
}

class _ChargingRingState extends State<ChargingRing> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 3200));

  bool get _animated => widget.mode == RingMode.flowing || widget.mode == RingMode.seeking;

  @override
  void initState() {
    super.initState();
    if (_animated) _spin.repeat();
  }

  @override
  void didUpdateWidget(ChargingRing old) {
    super.didUpdateWidget(old);
    if (_animated && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!_animated && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final target = switch (widget.mode) {
      RingMode.flowing => widget.loadFraction.clamp(0.0, 1.0),
      RingMode.alert || RingMode.complete => 1.0,
      _ => 0.0,
    };
    return SizedBox.square(
      dimension: widget.size,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: widget.tone),
        duration: Motion.slow,
        builder: (context, tone, _) => TweenAnimationBuilder<double>(
          tween: Tween(end: target),
          duration: Motion.value,
          curve: Motion.standard,
          builder: (context, fraction, _) => RepaintBoundary(
            child: CustomPaint(
              painter: _RingPainter(
                spin: _spin,
                mode: widget.mode,
                tone: tone ?? widget.tone,
                track: p.border,
                tick: p.borderStrong,
                background: p.surface,
                fraction: fraction,
              ),
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.spin,
    required this.mode,
    required this.tone,
    required this.track,
    required this.tick,
    required this.background,
    required this.fraction,
  }) : super(repaint: spin);

  final Animation<double> spin;
  final RingMode mode;
  final Color tone;
  final Color track;
  final Color tick;
  final Color background;
  final double fraction;

  static const _top = -math.pi / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outer = size.shortestSide / 2;
    final t = spin.value;
    final dormant = mode == RingMode.dormant;

    // Soft inner field (breathes while flowing).
    final breathe = mode == RingMode.flowing ? 0.5 + 0.5 * math.sin(t * 2 * math.pi) : 0.0;
    final fieldAlpha = switch (mode) {
      RingMode.flowing => 0.10 + 0.06 * breathe,
      RingMode.alert => 0.08,
      RingMode.complete => 0.07,
      RingMode.seeking => 0.05,
      _ => 0.03,
    };
    canvas.drawCircle(
      c,
      outer * 0.78,
      Paint()
        ..shader = RadialGradient(colors: [tone.withValues(alpha: fieldAlpha), tone.withValues(alpha: 0)])
            .createShader(Rect.fromCircle(center: c, radius: outer * 0.78)),
    );

    // Gauge ticks (engineering scale), major every 10 %.
    final tickPaint = Paint()
      ..color = tick.withValues(alpha: dormant ? 0.35 : 0.8)
      ..strokeCap = StrokeCap.round;
    const ticks = 60;
    for (var i = 0; i < ticks; i++) {
      final a = _top + i / ticks * 2 * math.pi;
      final major = i % 6 == 0;
      final lit = !dormant && (i / ticks) < fraction && mode == RingMode.flowing;
      tickPaint
        ..strokeWidth = major ? 1.6 : 1
        ..color = lit ? tone.withValues(alpha: 0.9) : tick.withValues(alpha: dormant ? 0.3 : 0.7);
      final r1 = outer - 2;
      final r0 = outer - (major ? 9 : 6);
      final d = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(c + d * r0, c + d * r1, tickPaint);
    }

    // Track.
    final ringR = outer - 22;
    final stroke = math.max(8.0, outer * 0.055);
    final rect = Rect.fromCircle(center: c, radius: ringR);
    canvas.drawCircle(c, ringR, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track.withValues(alpha: dormant ? 0.5 : 1));

    // Value arc with glow.
    if (fraction > 0.002) {
      final sweep = 2 * math.pi * fraction;
      final alpha = mode == RingMode.alert ? 0.55 : 1.0;
      final shader = SweepGradient(
        startAngle: 0,
        endAngle: math.max(sweep, 0.01),
        colors: [tone.withValues(alpha: 0.25 * alpha), tone.withValues(alpha: alpha)],
        transform: const GradientRotation(_top),
      ).createShader(rect);
      canvas.drawArc(rect, _top, sweep, false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 2.2
        ..color = tone.withValues(alpha: 0.16 * alpha)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10));
      canvas.drawArc(rect, _top, sweep, false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = fraction >= 0.999 ? StrokeCap.butt : StrokeCap.round
        ..shader = shader);

      if (mode == RingMode.flowing) {
        // Leading node.
        final a = _top + sweep;
        final head = c + Offset(math.cos(a), math.sin(a)) * ringR;
        canvas.drawCircle(head, stroke * 0.95, Paint()..color = background);
        canvas.drawCircle(head, stroke * 0.62, Paint()..color = tone);
      }
    }

    // Motion layer.
    if (mode == RingMode.flowing) {
      // Energy comets travelling along the inner orbit.
      final orbit = ringR - stroke * 1.7;
      final orect = Rect.fromCircle(center: c, radius: orbit);
      for (var k = 0; k < 2; k++) {
        final head = _top + (t + k / 2) * 2 * math.pi;
        const len = math.pi * 0.45;
        canvas.drawArc(orect, head - len, len, false, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..shader = SweepGradient(
            startAngle: 0,
            endAngle: len,
            colors: [tone.withValues(alpha: 0), tone.withValues(alpha: 0.75)],
            transform: GradientRotation(head - len),
          ).createShader(orect));
      }
    } else if (mode == RingMode.seeking) {
      final head = _top + t * 2 * math.pi * 1.0;
      const len = math.pi * 0.6;
      canvas.drawArc(rect, head - len, len, false, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: len,
          colors: [tone.withValues(alpha: 0), tone.withValues(alpha: 0.9)],
          transform: GradientRotation(head - len),
        ).createShader(rect));
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.mode != mode || o.tone != tone || o.fraction != fraction || o.track != track || o.background != background;
}
