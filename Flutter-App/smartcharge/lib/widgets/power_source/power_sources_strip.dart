import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../common/status_presentation.dart';
import '../status_chip/status_chip.dart';

/// Keeps the two power domains visibly separate:
/// GRID (the only EV energy source) vs ELECTRONICS BACKUP (control
/// electronics only), plus whether the EV outlet is energized.
class PowerSourcesStrip extends StatelessWidget {
  const PowerSourcesStrip({super.key, required this.status, required this.live, required this.charging});

  final WallboxStatus status;
  final bool live;
  final bool charging;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final grid = !live
        ? _Cell(context.trs('GRID'), '—', Tone.neutral, IndicatorShape.hollow)
        : status.gridAvailable
            ? _Cell(context.trs('GRID'), context.trs('ONLINE'), Tone.positive, IndicatorShape.filled)
            : _Cell(context.trs('GRID'), 'OFFLINE', Tone.warning, IndicatorShape.hollow);
    final backup = !live
        ? _Cell(context.trs('ELECTRONICS BACKUP'), '—', Tone.neutral, IndicatorShape.hollow)
        : status.backupActive
            ? _Cell(context.trs('ELECTRONICS BACKUP'), 'ACTIVE', Tone.warning, IndicatorShape.filled)
            : _Cell(context.trs('ELECTRONICS BACKUP'), context.trs('STANDBY'), Tone.neutral, IndicatorShape.hollow);
    final outlet = !live
        ? const _Cell('EV CHARGING', '—', Tone.neutral, IndicatorShape.hollow)
        : charging
            ? const _Cell('EV CHARGING', 'ACTIVE', Tone.positive, IndicatorShape.filled)
            : _Cell('EV CHARGING', context.trs('STOPPED'), status.gridAvailable ? Tone.neutral : Tone.warning, IndicatorShape.square);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.md),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: Radii.card,
        border: Border.all(color: p.border),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            Expanded(flex: 4, child: grid),
            VerticalDivider(width: 1, color: p.border),
            Expanded(flex: 5, child: backup),
            VerticalDivider(width: 1, color: p.border),
            Expanded(flex: 4, child: outlet),
          ],
        ),
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell(this.title, this.value, this.tone, this.shape);

  final String title;
  final String value;
  final Tone tone;
  final IndicatorShape shape;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = tone.color(p);
    return Semantics(
      label: '$title: $value',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(title, style: AppType.overline(p).copyWith(fontSize: 9, letterSpacing: 1.1), maxLines: 1),
            ),
            const SizedBox(height: 7),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                StatusDot(color: color, shape: shape, size: 7, glow: shape == IndicatorShape.filled && tone != Tone.neutral),
                const SizedBox(width: 6),
                Flexible(
                  child: AnimatedSwitcher(
                    duration: Motion.base,
                    child: Text(
                      value,
                      key: ValueKey(value),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: color),
                      maxLines: 1,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
