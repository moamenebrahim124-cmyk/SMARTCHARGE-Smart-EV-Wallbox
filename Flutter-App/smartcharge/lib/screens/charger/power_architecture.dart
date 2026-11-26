import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/constants/brand.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../widgets/common/surfaces.dart';

/// Live single-line diagram of the two separated power domains.
/// Makes it explicit that the backup battery never reaches the EV outlet.
class PowerArchitectureCard extends StatelessWidget {
  const PowerArchitectureCard({super.key, required this.status, required this.live});

  final WallboxStatus status;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final grid = live && status.gridAvailable;
    final closed = live && status.contactorState == ContactorState.closed;
    final backup = live && status.backupActive;
    final contactorFault = status.contactorState == ContactorState.fault;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.trs('EV CHARGING PATH · 230 VAC'), style: AppType.overline(p)),
          const SizedBox(height: Space.md),
          Row(
            children: [
              _Node(icon: Icons.electrical_services_rounded, label: 'Grid\n230 VAC', on: grid, off: live && !grid),
              _Link(energized: grid),
              _Node(icon: Icons.shield_outlined, label: 'MCB\n${HardwareSpec.protectiveDeviceRatingA.toInt()} A', on: grid),
              _Link(energized: grid),
              _Node(
                icon: closed ? Icons.toggle_on_rounded : Icons.toggle_off_outlined,
                label: 'Contactor\n${contactorFault ? 'FAULT' : closed ? 'CLOSED' : context.trs('OPEN')}',
                on: grid && closed,
                fault: contactorFault,
              ),
              _Link(energized: grid && closed),
              _Node(icon: Icons.ev_station_rounded, label: 'EV outlet\n${grid && closed ? 'LIVE' : context.trs('OFF')}', on: grid && closed),
            ],
          ),
          const SizedBox(height: Space.lg),
          Divider(color: p.border),
          const SizedBox(height: Space.lg),
          Text(context.trs('CONTROL ELECTRONICS · LOW VOLTAGE'), style: AppType.overline(p)),
          const SizedBox(height: Space.md),
          Row(
            children: [
              _Node(icon: Icons.electrical_services_rounded, label: 'Grid\nAC', on: grid, off: live && !grid),
              _Link(energized: grid),
              _Node(icon: Icons.power_input_rounded, label: 'Isolated\nPSU', on: grid),
              _Link(energized: grid || backup),
              _Node(icon: Icons.memory_rounded, label: 'ESP32 · TFT\nRFID', on: live, wide: true),
              _Link(energized: backup, reverse: true, warn: true),
              _Node(icon: Icons.battery_charging_full_rounded, label: 'Backup\n${backup ? 'ACTIVE' : context.trs('STANDBY')}', on: backup, warn: true),
            ],
          ),
          const SizedBox(height: Space.lg),
          Container(
            padding: const EdgeInsets.all(Space.md),
            decoration: BoxDecoration(color: p.surfaceSunken, borderRadius: Radii.control),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: p.textSecondary),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    'The backup battery powers only the control electronics. It is not connected to the EV outlet '
                    'and cannot charge the vehicle. The relay switches the contactor coil, never the charging current.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({required this.icon, required this.label, required this.on, this.off = false, this.fault = false, this.warn = false, this.wide = false});

  final IconData icon;
  final String label;
  final bool on;
  final bool off;
  final bool fault;
  final bool warn;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = fault
        ? p.critical
        : off
            ? p.warning
            : on
                ? (warn ? p.warning : p.positive)
                : p.textTertiary;
    return Semantics(
      label: label.replaceAll('\n', ' '),
      child: SizedBox(
        width: wide ? 64 : 56,
        child: Column(
          children: [
            AnimatedContainer(
              duration: Motion.base,
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: on || fault || off ? 0.12 : 0.04),
                borderRadius: BorderRadius.circular(Radii.sm),
                border: Border.all(color: color.withValues(alpha: on || fault || off ? 0.5 : 0.25)),
              ),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              style: TextStyle(fontSize: 9.5, height: 1.25, fontWeight: FontWeight.w600, letterSpacing: 0.3, color: on || fault || off ? p.textPrimary : p.textTertiary),
            ),
          ],
        ),
      ),
    );
  }
}

/// Connector; animated flow dashes when energized.
class _Link extends StatefulWidget {
  const _Link({required this.energized, this.reverse = false, this.warn = false});
  final bool energized;
  final bool reverse;
  final bool warn;

  @override
  State<_Link> createState() => _LinkState();
}

class _LinkState extends State<_Link> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    if (widget.energized) _c.repeat();
  }

  @override
  void didUpdateWidget(_Link old) {
    super.didUpdateWidget(old);
    if (widget.energized && !_c.isAnimating) _c.repeat();
    if (!widget.energized && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 26),
        child: SizedBox(
          height: 8,
          child: CustomPaint(
            painter: _LinkPainter(
              _c,
              widget.energized ? (widget.warn ? p.warning : p.positive) : p.borderStrong,
              widget.energized,
              widget.reverse,
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkPainter extends CustomPainter {
  _LinkPainter(this.anim, this.color, this.energized, this.reverse) : super(repaint: anim);
  final Animation<double> anim;
  final Color color;
  final bool energized;
  final bool reverse;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final base = Paint()
      ..color = color.withValues(alpha: energized ? 0.35 : 1)
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), base);
    if (!energized) return;
    const dash = 6.0, gap = 8.0;
    final shift = anim.value * (dash + gap) * (reverse ? -1 : 1);
    final p = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(2, 0, size.width - 4, size.height));
    for (double x = -dash - gap + shift; x < size.width; x += dash + gap) {
      canvas.drawLine(Offset(x, y), Offset(x + dash, y), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LinkPainter o) => o.color != color || o.energized != energized;
}
