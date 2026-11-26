import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../vehicle/top_down_car.dart';

enum SceneComponent { grid, wallbox, cable, vehicle }

enum WallboxHealth { idle, ready, charging, fault, offline }

/// Everything the scene draws. Built by the caller from verified telemetry
/// (live mode) or from the twin's scrubbed simulation (simulated mode); the
/// scene itself never decides what is true.
@immutable
class SceneModel {
  const SceneModel({
    required this.flowing,
    required this.simulated,
    required this.health,
    this.gridOk,
    this.socFraction,
    this.blocked = false,
    this.complete = false,
    required this.gridLabel,
    required this.wallboxLabel,
    required this.vehicleLabel,
    this.flowLabel,
    this.qualityLabel,
  });

  /// Energy is flowing: live → measured power while CHARGING with the
  /// contactor closed; simulated → the scrubbed plan is in a charging slot.
  final bool flowing;
  final bool simulated;
  final WallboxHealth health;
  final bool? gridOk;
  final double? socFraction;

  /// A constraint (overcurrent, house headroom) makes the plan impossible.
  final bool blocked;
  final bool complete;
  final String gridLabel;
  final String wallboxLabel;
  final String vehicleLabel;
  final String? flowLabel;

  /// LIVE / SIMULATED / STALE / OFFLINE… shown on the scene.
  final String? qualityLabel;
}

/// Digital Twin energy scene: grid → wallbox → cable → vehicle in a layered 2.5D
/// composition (perspective floor, lighting, energy path). Pure Flutter +
/// CustomPainter; no 3D engine, no network assets.
class EnergyScene extends StatefulWidget {
  const EnergyScene({super.key, required this.model, this.onTap, this.maxHeight = 360});

  final SceneModel model;
  final ValueChanged<SceneComponent>? onTap;
  final double maxHeight;

  @override
  State<EnergyScene> createState() => _EnergySceneState();
}

class _EnergySceneState extends State<EnergyScene> with SingleTickerProviderStateMixin {
  late final AnimationController _flow = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  bool get _reduceMotion => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(EnergyScene old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = widget.model.flowing && !widget.model.blocked && !_reduceMotion;
    if (run && !_flow.isAnimating) {
      _flow.repeat();
    } else if (!run && _flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  void _tap(SceneComponent c) {
    HapticFeedback.selectionClick();
    widget.onTap?.call(c);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final m = widget.model;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = math.min(widget.maxHeight, w * 1.02);
      final g = _Geometry(w, h);
      final healthColor = switch (m.health) {
        WallboxHealth.charging => p.positive,
        WallboxHealth.ready => p.accent,
        WallboxHealth.fault => p.critical,
        WallboxHealth.offline => p.neutral,
        WallboxHealth.idle => p.textTertiary,
      };
      return SizedBox(
        width: w,
        height: h,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _flow,
                  builder: (context, _) => CustomPaint(
                    painter: _ScenePainter(
                      g: g,
                      p: p,
                      t: _flow.value,
                      flowing: m.flowing && !m.blocked,
                      simulated: m.simulated,
                      reduceMotion: _reduceMotion,
                      blocked: m.blocked,
                      gridOk: m.gridOk,
                      health: healthColor,
                    ),
                  ),
                ),
              ),
            ),
            // Grid node.
            _hit(g.grid, const Size(64, 64), SceneComponent.grid, 'Grid supply: ${m.gridLabel}',
                _GridNode(ok: m.gridOk, color: m.gridOk == false ? p.warning : p.accent)),
            _label(g.grid + const Offset(0, 40), context.trs('GRID'), context.trs(m.gridLabel), p),
            // Wallbox.
            _hit(g.wallbox, g.wallboxSize, SceneComponent.wallbox, 'Wallbox: ${m.wallboxLabel}',
                _Wallbox(size: g.wallboxSize, color: healthColor, active: m.health == WallboxHealth.charging || m.flowing)),
            _label(g.wallbox + Offset(0, g.wallboxSize.height / 2 + 14), context.trs('WALLBOX'), context.trs(m.wallboxLabel), p),
            // Vehicle.
            Positioned(
              left: g.car.dx - g.carW * 0.8,
              top: g.car.dy - g.carH / 2,
              child: Semantics(
                button: widget.onTap != null,
                label: 'Vehicle: ${m.vehicleLabel}',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap == null ? null : () => _tap(SceneComponent.vehicle),
                  child: TopDownCar(
                    width: g.carW,
                    fraction: m.socFraction,
                    charging: m.flowing && !m.blocked,
                    color: m.simulated ? Color.lerp(p.accent, p.positive, 0.35) : null,
                  ),
                ),
              ),
            ),
            _label(Offset(g.car.dx, g.car.dy + g.carH / 2 + 12), context.trs('VEHICLE'), context.trs(m.vehicleLabel), p),
            // Cable / energy flow.
            _hit(g.cableMid, const Size(76, 52), SceneComponent.cable, 'Energy flow: ${m.flowLabel ?? 'none'}',
                const SizedBox.expand()),
            if (m.flowLabel != null)
              Positioned(
                left: g.cableMid.dx - 60,
                top: g.cableMid.dy + 18,
                width: 120,
                child: IgnorePointer(
                  child: Text(m.flowLabel!,
                      textAlign: TextAlign.center,
                      style: AppType.mono(p).copyWith(fontSize: 11, color: m.flowing ? p.textPrimary : p.textTertiary)),
                ),
              ),
            if (m.qualityLabel != null)
              Positioned(
                right: 8,
                top: 8,
                child: _QualityTag(label: m.qualityLabel!, simulated: m.simulated),
              ),
            if (m.blocked)
              Positioned(
                left: g.cableMid.dx - 70,
                top: g.cableMid.dy - 36,
                width: 140,
                child: IgnorePointer(
                  child: Text(context.trs('CONSTRAINT BLOCKS FLOW'),
                      textAlign: TextAlign.center, style: AppType.overline(p).copyWith(color: p.critical, fontSize: 9)),
                ),
              ),
          ],
        ),
      );
    });
  }

  Widget _hit(Offset c, Size s, SceneComponent comp, String label, Widget child) => Positioned(
        left: c.dx - s.width / 2,
        top: c.dy - s.height / 2,
        width: math.max(s.width, 48),
        height: math.max(s.height, 48),
        child: Semantics(
          button: widget.onTap != null,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap == null ? null : () => _tap(comp),
            child: Center(child: child),
          ),
        ),
      );

  Widget _label(Offset c, String title, String value, AppPalette p) => Positioned(
        left: c.dx - 70,
        top: c.dy - 6,
        width: 140,
        child: IgnorePointer(
          child: Column(
            children: [
              Text(title, style: AppType.overline(p).copyWith(fontSize: 8.5, letterSpacing: 1.6)),
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.textSecondary)),
            ],
          ),
        ),
      );
}

class _Geometry {
  _Geometry(this.w, this.h)
      : carW = math.min(w * 0.25, 112),
        wallboxSize = Size(math.min(w * 0.17, 66), math.min(w * 0.24, 94)) {
    carH = carW * TopDownCar.aspect;
    car = Offset(w * 0.71, h * 0.46);
    wallbox = Offset(w * 0.2, h * 0.5);
    grid = Offset(w * 0.2, h * 0.13);
    port = Offset(car.dx - carW * 0.47, car.dy + carH * 0.2);
    cableStart = wallbox + Offset(0, wallboxSize.height / 2 - 6);
    cableMid = Offset((cableStart.dx + port.dx) / 2 + 6, h * 0.82);
  }

  final double w;
  final double h;
  final double carW;
  final Size wallboxSize;
  late final double carH;
  late final Offset car;
  late final Offset wallbox;
  late final Offset grid;
  late final Offset port;
  late final Offset cableStart;
  late final Offset cableMid;

  Path get gridLine => Path()
    ..moveTo(grid.dx, grid.dy + 22)
    ..lineTo(wallbox.dx, wallbox.dy - wallboxSize.height / 2);

  Path get cable => Path()
    ..moveTo(cableStart.dx, cableStart.dy)
    ..cubicTo(cableStart.dx, h * 0.92, port.dx - w * 0.22, h * 0.9, port.dx, port.dy);
}

class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.g,
    required this.p,
    required this.t,
    required this.flowing,
    required this.simulated,
    required this.reduceMotion,
    required this.blocked,
    required this.gridOk,
    required this.health,
  });

  final _Geometry g;
  final AppPalette p;
  final double t;
  final bool flowing;
  final bool simulated;
  final bool reduceMotion;
  final bool blocked;
  final bool? gridOk;
  final Color health;

  Color get _energy => simulated ? Color.lerp(p.accent, p.positive, 0.35)! : p.positive;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(22));
    canvas.save();
    canvas.clipRRect(rr);
    // Obsidian base with a soft key light from the top right.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.radial(Offset(size.width * 0.72, size.height * 0.28), size.width * 0.9, [
          Color.lerp(p.surfaceRaised, p.accent, 0.06)!,
          p.surface,
          p.surfaceSunken,
        ], const [0.0, 0.55, 1.0]),
    );
    _floor(canvas, size);
    // Light pool under the car.
    canvas.drawOval(
      Rect.fromCenter(center: g.car + Offset(0, g.carH * 0.05), width: g.carW * 2.2, height: g.carH * 1.05),
      Paint()
        ..shader = ui.Gradient.radial(g.car, g.carW * 1.2, [
          _energy.withValues(alpha: flowing ? 0.16 : 0.05),
          _energy.withValues(alpha: 0),
        ]),
    );
    canvas.restore();
    canvas.drawRRect(rr, Paint()
      ..style = PaintingStyle.stroke
      ..color = p.border);

    _path(canvas, g.gridLine, gridOk == false ? p.warning : _energy, dashedWhenIdle: true);
    _path(canvas, g.cable, blocked ? p.critical : _energy, thick: true);
    // Charge port.
    canvas.drawCircle(g.port, 4.5, Paint()..color = p.surfaceSunken);
    canvas.drawCircle(g.port, 4.5, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = flowing ? _energy : p.borderStrong);
  }

  void _floor(Canvas canvas, Size size) {
    // Perspective floor: lines converge to a vanishing point above the scene.
    final vp = Offset(size.width * 0.55, -size.height * 0.55);
    final line = Paint()
      ..color = p.chartGrid.withValues(alpha: 0.9)
      ..strokeWidth = 1;
    for (var i = -8; i <= 16; i++) {
      final x = size.width * i / 8;
      canvas.drawLine(Offset(x, size.height), vp + (Offset(x, size.height) - vp) * 0.42, line);
    }
    for (var k = 1; k <= 9; k++) {
      final f = math.pow(k / 9, 1.8).toDouble();
      final y = size.height * (0.32 + 0.68 * f);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line..color = p.chartGrid.withValues(alpha: 0.35 + 0.5 * f));
    }
  }

  void _path(Canvas canvas, Path path, Color color, {bool thick = false, bool dashedWhenIdle = false}) {
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = thick ? 5 : 2.5
      ..color = p.borderStrong;
    canvas.drawPath(path, track);
    if (!flowing) return;
    // Glow track.
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = thick ? 5 : 2.5
        ..color = color.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    for (final metric in path.computeMetrics()) {
      final len = metric.length;
      if (reduceMotion) {
        // Static direction marks instead of motion.
        for (var k = 1; k <= 3; k++) {
          final tan = metric.getTangentForOffset(len * k / 4);
          if (tan == null) continue;
          _chevron(canvas, tan.position, tan.angle, color);
        }
        continue;
      }
      final n = math.max(4, (len / 26).round());
      for (var k = 0; k < n; k++) {
        final f = (t + k / n) % 1.0;
        final tan = metric.getTangentForOffset(len * f);
        if (tan == null) continue;
        final fade = math.sin(f * math.pi);
        final r = thick ? 2.6 : 1.9;
        if (simulated) {
          // Simulated energy: hollow particles (never mistaken for measured flow).
          canvas.drawCircle(tan.position, r + 0.6, Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3
            ..color = color.withValues(alpha: 0.9 * fade));
        } else {
          canvas.drawCircle(tan.position, r + 2.5, Paint()
            ..color = color.withValues(alpha: 0.25 * fade)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
          canvas.drawCircle(tan.position, r, Paint()..color = Color.lerp(color, Colors.white, 0.4)!.withValues(alpha: fade));
        }
      }
    }
  }

  void _chevron(Canvas canvas, Offset at, double angle, Color color) {
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(-angle);
    canvas.drawPath(
      Path()
        ..moveTo(-4, -4)
        ..lineTo(2, 0)
        ..lineTo(-4, 4),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScenePainter o) =>
      o.t != t || o.flowing != flowing || o.simulated != simulated || o.blocked != blocked || o.gridOk != gridOk || o.health != health ||
      o.reduceMotion != reduceMotion || o.p != p || o.g.w != g.w || o.g.h != g.h;
}

class _GridNode extends StatelessWidget {
  const _GridNode({required this.ok, required this.color});
  final bool? ok;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: p.surfaceRaised,
        border: Border.all(color: ok == null ? p.borderStrong : color.withValues(alpha: 0.6), width: 1.4),
        boxShadow: [if (ok == true) BoxShadow(color: color.withValues(alpha: 0.18), blurRadius: 14)],
      ),
      child: Icon(ok == false ? Icons.power_off_rounded : Icons.electrical_services_rounded, size: 20, color: ok == null ? p.textTertiary : color),
    );
  }
}

class _Wallbox extends StatelessWidget {
  const _Wallbox({required this.size, required this.color, required this.active});
  final Size size;
  final Color color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size.width,
      height: size.height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size.width * 0.24),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [
          Color.lerp(p.surfaceRaised, Colors.white, 0.06)!,
          p.surfaceSunken,
        ]),
        border: Border.all(color: p.borderStrong),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 18, offset: const Offset(6, 10)),
          if (active) BoxShadow(color: color.withValues(alpha: 0.22), blurRadius: 22),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          // TFT screen.
          Container(
            width: size.width * 0.6,
            height: size.height * 0.2,
            decoration: BoxDecoration(
              color: const Color(0xFF070B0F),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.border),
            ),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: FractionallySizedBox(
              widthFactor: 0.6,
              child: Container(height: 2, color: color.withValues(alpha: 0.8)),
            ),
          ),
          // RFID / status ring.
          Container(
            width: size.width * 0.42,
            height: size.width * 0.42,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 2),
              boxShadow: [BoxShadow(color: color.withValues(alpha: active ? 0.5 : 0.15), blurRadius: active ? 12 : 4)],
            ),
            child: Icon(Icons.contactless_rounded, size: size.width * 0.22, color: color),
          ),
        ],
      ),
    );
  }
}

class _QualityTag extends StatelessWidget {
  const _QualityTag({required this.label, required this.simulated});
  final String label;
  final bool simulated;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = switch (label) {
      'LIVE' => p.positive,
      'SIMULATED' => const Color(0xFFB98BFF),
      'UNVERIFIED' || 'STALE' => p.warning,
      _ => p.neutral,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: p.surfaceSunken.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.withValues(alpha: 0.5)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(simulated ? context.trs('SIMULATION') : label, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 1, color: c)),
      ]),
    );
  }
}
