import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../twin/run_visuals.dart';

/// Colour of the wallbox status light.
Color statusLightColor(StatusLight l) => switch (l) {
      StatusLight.idle => const Color(0xFF8A94A3),
      StatusLight.authorized => const Color(0xFF22D3EE),
      StatusLight.charging => const Color(0xFF34D399),
      StatusLight.paused => const Color(0xFFF5B83D),
      StatusLight.fault => const Color(0xFFFF4D5E),
      StatusLight.off => const Color(0xFF1B2028),
    };

/// Digital Twin stage: generic EV + SmartCharge wallbox + cable as a layered
/// 2.5D illustration with parallax (drag to rotate, pinch to zoom, double-tap
/// to reset, slow idle sway). Self-drawn — no model file, no network, no
/// brand. Every animation follows [visuals] (simulated values).
class RunScene extends StatefulWidget {
  const RunScene({
    super.key,
    required this.visuals,
    this.socLabel,
    this.powerLabel,
    this.reduceEffects = false,
    this.height = 230,
    this.simulatedLabel = 'SIMULATED',
    this.safetyStopLabel = 'SAFETY STOP',
  });

  final RunVisuals visuals;
  final String? socLabel;
  final String? powerLabel;

  /// App setting "Reduce effects" (the OS reduce-motion setting is also honoured).
  final bool reduceEffects;
  final double height;
  final String simulatedLabel;
  final String safetyStopLabel;

  @override
  State<RunScene> createState() => RunSceneState();
}

@visibleForTesting
class RunSceneState extends State<RunScene> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  Duration _last = Duration.zero;
  double _clock = 0; // seconds, scaled by the time acceleration
  double _flow = 0; // particle phase (cable lengths)
  double _yaw = 0, _pitch = 0, _zoom = 1;
  double _baseZoom = 1;
  bool _touching = false;
  double _idle = 0;

  /// The animation ticker runs (false in the reduce-motion path).
  bool get ticking => _ticker.isActive;

  bool get reduced => widget.reduceEffects || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(RunScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    if (reduced) {
      if (_ticker.isActive) _ticker.stop();
    } else if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration now) {
    final dt = _last == Duration.zero ? 0.0 : (now - _last).inMicroseconds / 1e6;
    _last = now;
    final v = widget.visuals;
    setState(() {
      _clock += dt * v.timeScale;
      _flow = (_flow + dt * v.flowSpeed) % 1.0;
      if (!_touching) {
        _idle += dt;
        // Slow idle auto-rotation around the current pose.
        _yaw += (0.18 * math.sin(_idle * 0.25) - _yaw) * math.min(1, dt * 0.8);
      }
    });
  }

  void reset() => setState(() {
        _yaw = 0;
        _pitch = 0;
        _zoom = 1;
        _idle = 0;
      });

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.visuals;
    return Semantics(
      label: 'Digital Twin scene, simulated. ${widget.powerLabel ?? ''} ${widget.socLabel ?? ''}',
      child: GestureDetector(
        onScaleStart: (_) {
          _touching = true;
          _baseZoom = _zoom;
        },
        onScaleUpdate: (d) => setState(() {
          _yaw = (_yaw + d.focalPointDelta.dx * 0.006).clamp(-0.6, 0.6);
          _pitch = (_pitch + d.focalPointDelta.dy * 0.004).clamp(-0.3, 0.3);
          if (d.pointerCount > 1) _zoom = (_baseZoom * d.scale).clamp(0.8, 1.8);
        }),
        onScaleEnd: (_) => _touching = false,
        onDoubleTap: reset,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            height: widget.height,
            width: double.infinity,
            child: Stack(children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: RunScenePainter(
                      v: v,
                      clock: reduced ? 0 : _clock,
                      flow: _flow,
                      yaw: _yaw,
                      pitch: _pitch,
                      zoom: _zoom,
                      reduced: reduced,
                    ),
                  ),
                ),
              ),
              Positioned(left: 10, top: 10, child: _Tag(widget.simulatedLabel, const Color(0xFFB98BFF))),
              if (widget.powerLabel != null)
                Positioned(right: 10, top: 10, child: _Tag(widget.powerLabel!, statusLightColor(v.light))),
              if (widget.socLabel != null)
                Positioned(right: 10, bottom: 10, child: _Tag(widget.socLabel!, const Color(0xFF34D399))),
              if (v.safetyStop)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 12,
                  child: Center(child: _Tag(widget.safetyStopLabel, statusLightColor(StatusLight.fault), filled: true)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.color, {this.filled = false});
  final String text;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: filled ? color : const Color(0xCC0B0F14),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.7)),
        ),
        child: Text(text,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: filled ? Colors.white : color)),
      );
}

/// Layered painter: back wall (slow parallax) → wallbox → floor → car (fast
/// parallax). [clock] is in scaled seconds; [flow] is the particle phase.
class RunScenePainter extends CustomPainter {
  RunScenePainter({
    required this.v,
    required this.clock,
    required this.flow,
    required this.yaw,
    required this.pitch,
    required this.zoom,
    required this.reduced,
  });

  final RunVisuals v;
  final double clock;
  final double flow;
  final double yaw;
  final double pitch;
  final double zoom;
  final bool reduced;

  static const _stageTop = Color(0xFF111824);
  static const _stageBottom = Color(0xFF06090D);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    // Stage background.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: const [_stageTop, _stageBottom])
            .createShader(Offset.zero & size),
    );
    canvas.save();
    canvas.translate(w / 2, h / 2);
    canvas.scale(zoom);
    canvas.translate(-w / 2, -h / 2);

    Offset par(double depth) => Offset(-yaw * 60 * depth, -pitch * 40 * depth);

    // Layer 1: back wall + light (depth 0.3).
    final wallOff = par(0.3);
    final wall = Rect.fromLTWH(w * 0.04, h * 0.08, w * 0.92, h * 0.58).shift(wallOff);
    canvas.drawRRect(RRect.fromRectAndRadius(wall, const Radius.circular(10)), Paint()..color = const Color(0xFF151D29));
    final lightColor = statusLightColor(v.light);
    canvas.drawCircle(
      Offset(w * 0.2, h * 0.36) + wallOff,
      w * 0.28,
      Paint()
        ..shader = RadialGradient(colors: [lightColor.withValues(alpha: v.light == StatusLight.off ? 0 : 0.10), Colors.transparent])
            .createShader(Rect.fromCircle(center: Offset(w * 0.2, h * 0.36) + wallOff, radius: w * 0.28)),
    );

    // Layer 2: floor with perspective lines (depth 0.6).
    final floorY = h * 0.72 + par(0.6).dy;
    final fl = Paint()
      ..color = const Color(0xFF223042)
      ..strokeWidth = 1;
    for (var i = -6; i <= 14; i++) {
      final x = w * i / 8 + par(0.6).dx;
      canvas.drawLine(Offset(x, h), Offset(w * 0.5 + (x - w * 0.5) * 0.45 + par(0.6).dx * 0.4, floorY), fl);
    }
    canvas.drawLine(Offset(0, floorY), Offset(w, floorY), fl..color = const Color(0xFF2C3D53));

    // Layer 3: wallbox (on the wall, depth 0.5).
    final wbOff = par(0.5);
    final wb = Rect.fromCenter(center: Offset(w * 0.2, h * 0.4) + wbOff, width: w * 0.11, height: h * 0.3);
    canvas.drawRRect(RRect.fromRectAndRadius(wb.shift(const Offset(4, 6)), const Radius.circular(10)), Paint()..color = Colors.black54);
    canvas.drawRRect(
      RRect.fromRectAndRadius(wb, const Radius.circular(10)),
      Paint()
        ..shader = const LinearGradient(colors: [Color(0xFF2B3442), Color(0xFF151A22)], begin: Alignment.topLeft, end: Alignment.bottomRight)
            .createShader(wb),
    );
    // Screen.
    final scr = Rect.fromLTWH(wb.left + wb.width * 0.15, wb.top + wb.height * 0.12, wb.width * 0.7, wb.height * 0.22);
    canvas.drawRRect(RRect.fromRectAndRadius(scr, const Radius.circular(3)), Paint()..color = const Color(0xFF05080B));
    // Status light (pulse / blink / flicker follow the state).
    var a = 1.0;
    if (!reduced) {
      if (v.light == StatusLight.charging) a = 0.65 + 0.35 * (0.5 + 0.5 * math.sin(clock * 3));
      if (v.light == StatusLight.fault) a = (clock * 2.5) % 1 < 0.5 ? 1 : 0.15;
      if (v.flicker) a *= 0.55 + 0.45 * ((math.sin(clock * 37) * math.sin(clock * 13)).abs());
    }
    final lc = Offset(wb.center.dx, wb.top + wb.height * 0.62);
    if (v.light != StatusLight.off) {
      canvas.drawCircle(lc, wb.width * 0.32, Paint()
        ..color = lightColor.withValues(alpha: 0.35 * a)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
    }
    canvas.drawCircle(lc, wb.width * 0.2, Paint()..color = lightColor.withValues(alpha: v.light == StatusLight.off ? 1 : a));

    // Layer 4: car (depth 1.0).
    final carOff = par(1.0);
    final cw = w * 0.5, ch = cw * 0.36;
    final carRect = Rect.fromLTWH(w * 0.43, floorY - ch * 0.98, cw, ch).shift(Offset(carOff.dx, 0));
    _car(canvas, carRect, v.socFill);

    // Cable wallbox → car port, with energy particles.
    final port = Offset(carRect.left + cw * 0.12, carRect.top + ch * 0.45);
    final cs = Offset(wb.center.dx, wb.bottom - 4);
    final cable = Path()
      ..moveTo(cs.dx, cs.dy)
      ..cubicTo(cs.dx, floorY + h * 0.12, port.dx - w * 0.12, floorY + h * 0.1, port.dx, port.dy);
    canvas.drawPath(cable, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF2E3846));
    if (v.flowing) {
      const energy = Color(0xFF5EEAD4);
      canvas.drawPath(cable, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..color = energy.withValues(alpha: 0.30 * v.flowBrightness)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
      for (final m in cable.computeMetrics()) {
        final n = math.max(5, (m.length / 22).round());
        for (var k = 0; k < n; k++) {
          final f = reduced ? (k + 0.5) / n : (flow + k / n) % 1.0;
          final tan = m.getTangentForOffset(m.length * f);
          if (tan == null) continue;
          final fade = reduced ? 0.8 : math.sin(f * math.pi);
          canvas.drawCircle(tan.position, 2.6, Paint()..color = energy.withValues(alpha: fade * (0.4 + 0.6 * v.flowBrightness)));
        }
      }
    }
    canvas.restore();

    // Outage: the whole scene dims.
    if (v.dim) canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black.withValues(alpha: 0.55));
    // Fault: red alert pulse around the stage.
    if (v.alertPulse) {
      final pa = reduced ? 0.8 : 0.35 + 0.65 * (0.5 + 0.5 * math.sin(clock * 6));
      canvas.drawRRect(
        RRect.fromRectAndRadius((Offset.zero & size).deflate(2), const Radius.circular(16)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..color = statusLightColor(StatusLight.fault).withValues(alpha: pa),
      );
    }
  }

  /// Generic side-view hatchback (self-drawn, no brand) with a battery bar.
  void _car(Canvas canvas, Rect r, double? soc) {
    final body = Path()
      ..moveTo(r.left + r.width * 0.02, r.bottom - r.height * 0.22)
      ..lineTo(r.left + r.width * 0.04, r.top + r.height * 0.42)
      ..quadraticBezierTo(r.left + r.width * 0.12, r.top + r.height * 0.36, r.left + r.width * 0.26, r.top + r.height * 0.34)
      ..lineTo(r.left + r.width * 0.38, r.top + r.height * 0.04)
      ..lineTo(r.left + r.width * 0.74, r.top + r.height * 0.02)
      ..quadraticBezierTo(r.left + r.width * 0.9, r.top + r.height * 0.1, r.left + r.width * 0.97, r.top + r.height * 0.42)
      ..lineTo(r.right, r.bottom - r.height * 0.22)
      ..close();
    canvas.drawPath(body.shift(const Offset(0, 6)), Paint()
      ..color = Colors.black54
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    canvas.drawPath(
      body,
      Paint()
        ..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFCBD5E1), Color(0xFF64748B)])
            .createShader(r),
    );
    // Windows.
    final win = Path()
      ..moveTo(r.left + r.width * 0.30, r.top + r.height * 0.36)
      ..lineTo(r.left + r.width * 0.40, r.top + r.height * 0.1)
      ..lineTo(r.left + r.width * 0.72, r.top + r.height * 0.09)
      ..quadraticBezierTo(r.left + r.width * 0.84, r.top + r.height * 0.16, r.left + r.width * 0.88, r.top + r.height * 0.36)
      ..close();
    canvas.drawPath(win, Paint()..color = const Color(0xFF1E293B));
    canvas.drawLine(Offset(r.left + r.width * 0.57, r.top + r.height * 0.09), Offset(r.left + r.width * 0.57, r.top + r.height * 0.36),
        Paint()
          ..color = const Color(0xFF94A3B8)
          ..strokeWidth = 2);
    // Wheels.
    for (final x in [0.22, 0.8]) {
      final c = Offset(r.left + r.width * x, r.bottom - r.height * 0.2);
      canvas.drawCircle(c, r.height * 0.22, Paint()..color = const Color(0xFF0F141A));
      canvas.drawCircle(c, r.height * 0.11, Paint()..color = const Color(0xFF94A3B8));
    }
    // Charge port.
    canvas.drawCircle(Offset(r.left + r.width * 0.12, r.top + r.height * 0.45), 4, Paint()..color = const Color(0xFF0B1220));
    // Battery bar (estimated SoC, user-entered start).
    if (soc != null) {
      final bar = Rect.fromLTWH(r.left + r.width * 0.3, r.top - r.height * 0.32, r.width * 0.42, r.height * 0.16);
      canvas.drawRRect(RRect.fromRectAndRadius(bar, const Radius.circular(4)), Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = const Color(0xFF94A3B8));
      final fill = Rect.fromLTWH(bar.left + 2, bar.top + 2, (bar.width - 4) * soc, bar.height - 4);
      final fc = Color.lerp(const Color(0xFFF5B83D), const Color(0xFF34D399), soc)!;
      canvas.drawRRect(RRect.fromRectAndRadius(fill, const Radius.circular(3)), Paint()..color = fc);
      canvas.drawRect(Rect.fromLTWH(bar.right, bar.center.dy - 3, 3, 6), Paint()..color = const Color(0xFF94A3B8));
    }
  }

  @override
  bool shouldRepaint(RunScenePainter o) =>
      o.clock != clock || o.flow != flow || o.yaw != yaw || o.pitch != pitch || o.zoom != zoom || o.reduced != reduced || !identical(o.v, v);
}
