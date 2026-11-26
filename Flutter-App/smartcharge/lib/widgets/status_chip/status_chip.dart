import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../common/status_presentation.dart';

/// Shape-coded indicator so status never relies on color alone:
/// ● active/online   ○ inactive/standby   ■ stopped   ▲ warning/fault
enum IndicatorShape { filled, hollow, square, triangle }

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.color, this.shape = IndicatorShape.filled, this.size = 8, this.glow = false});

  final Color color;
  final IndicatorShape shape;
  final double size;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size + 2,
      child: CustomPaint(painter: _DotPainter(color, shape, glow)),
    );
  }
}

class _DotPainter extends CustomPainter {
  _DotPainter(this.color, this.shape, this.glow);
  final Color color;
  final IndicatorShape shape;
  final bool glow;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 1;
    final fill = Paint()..color = color;
    if (glow) {
      canvas.drawCircle(c, r + 2, Paint()
        ..color = color.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    }
    switch (shape) {
      case IndicatorShape.filled:
        canvas.drawCircle(c, r, fill);
      case IndicatorShape.hollow:
        canvas.drawCircle(c, r - 0.75, Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
      case IndicatorShape.square:
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCircle(center: c, radius: r * 0.85), const Radius.circular(1.5)), fill);
      case IndicatorShape.triangle:
        final path = Path()
          ..moveTo(c.dx, c.dy - r)
          ..lineTo(c.dx + r, c.dy + r * 0.8)
          ..lineTo(c.dx - r, c.dy + r * 0.8)
          ..close();
        canvas.drawPath(path, fill);
    }
  }

  @override
  bool shouldRepaint(_DotPainter old) => old.color != color || old.shape != shape || old.glow != glow;
}

/// Compact pill: indicator + uppercase label.
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.label, required this.tone, this.shape = IndicatorShape.filled, this.icon, this.dense = false});

  final String label;
  final Tone tone;
  final IndicatorShape shape;
  final IconData? icon;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = tone.color(p);
    return AnimatedContainer(
      duration: Motion.base,
      padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 10, vertical: dense ? 4 : 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: Radii.chip,
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null)
            Icon(icon, size: dense ? 13 : 15, color: color)
          else
            StatusDot(color: color, shape: shape, size: dense ? 6 : 7),
          SizedBox(width: dense ? 5 : 7),
          Text(
            context.trs(label).toUpperCase(),
            style: TextStyle(
              fontSize: dense ? 10 : 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
