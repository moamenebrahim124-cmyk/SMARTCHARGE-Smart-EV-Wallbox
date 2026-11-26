import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/charging_session.dart';
import '../common/status_presentation.dart';
import '../common/data_badge.dart';
import '../common/surfaces.dart';
import '../status_chip/status_chip.dart';

/// A grid of labelled stats ("key figures") used in session summaries.
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.items, this.columns = 2});

  final List<StatItem> items;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final rows = <Widget>[];
    for (var i = 0; i < items.length; i += columns) {
      final slice = items.sublist(i, (i + columns).clamp(0, items.length));
      rows.add(IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var j = 0; j < columns; j++) ...[
              if (j > 0) VerticalDivider(width: Space.xxl, color: p.border),
              Expanded(child: j < slice.length ? slice[j] : const SizedBox()),
            ],
          ],
        ),
      ));
      if (i + columns < items.length) {
        rows.add(Padding(padding: const EdgeInsets.symmetric(vertical: Space.md), child: Divider(color: p.border)));
      }
    }
    return Column(children: rows);
  }
}

class StatItem extends StatelessWidget {
  const StatItem({super.key, required this.label, required this.value, this.unit = '', this.emphasis = false});

  final String label;
  final String value;
  final String unit;
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: '$label: $value $unit',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.trs(label).toUpperCase(), style: AppType.overline(p), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: ValueUnit(
              value: value,
              unit: unit,
              style: emphasis ? AppType.valueLarge(p) : AppType.valueSmall(p).copyWith(fontSize: 17),
            ),
          ),
        ],
      ),
    );
  }
}

/// History row: date/time rail on the left, energy as the primary figure.
class SessionTile extends StatelessWidget {
  const SessionTile({super.key, required this.session, required this.onTap, this.maxEnergyWh = 1});

  final ChargingSession session;
  final VoidCallback onTap;

  /// Largest energy in the list — draws a proportional energy bar.
  final double maxEnergyWh;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = session;
    final tone = sessionStatusTone(s.finalStatus);
    final e = Fmt.energy(s.energyMeasured ? s.energyWh : null);
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md + 2, Space.md, Space.md + 2),
      semanticLabel: '${Fmt.relativeDay(s.startTime)} at ${Fmt.time(s.startTime)}, '
          '${e.value} ${e.unit}, ${Fmt.duration(s.duration())}, ${sessionStatusLabel(s.finalStatus)}',
      child: ExcludeSemantics(
        child: Row(
          children: [
            SizedBox(
              width: 52,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(Fmt.time(s.startTime), style: AppType.valueSmall(p)),
                  const SizedBox(height: 3),
                  Text(Fmt.duration(s.duration()), style: AppType.mono(p).copyWith(fontSize: 11, color: p.textTertiary)),
                ],
              ),
            ),
            Container(width: 1, height: 38, color: p.border, margin: const EdgeInsets.symmetric(horizontal: Space.md)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      ValueUnit(value: e.value, unit: e.unit, style: AppType.valueMedium(p).copyWith(fontSize: 20)),
                      // Sessions of the virtual wallbox (and Twin live runs) are always tagged.
                      if (s.sessionId.startsWith('SIM'))
                        const Padding(
                          padding: EdgeInsetsDirectional.only(start: 6),
                          child: DataBadge('SIMULATED', key: Key('session-simulated'), color: Color(0xFFB98BFF)),
                        ),
                      const Spacer(),
                      Text('${Fmt.kw(s.averagePowerW)} avg', style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: (s.energyWh / maxEnergyWh).clamp(0.02, 1.0),
                            minHeight: 3,
                            backgroundColor: p.surfaceSunken,
                            color: tone == Tone.positive ? p.accent : tone.color(p),
                          ),
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      StatusDot(
                        color: tone.color(p),
                        size: 6,
                        shape: switch (tone) {
                          Tone.positive => IndicatorShape.filled,
                          Tone.neutral => IndicatorShape.square,
                          _ => IndicatorShape.triangle,
                        },
                      ),
                      const SizedBox(width: 5),
                      Text(sessionStatusLabel(s.finalStatus), style: TextStyle(fontSize: 11, color: p.textSecondary)),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.xs),
            Icon(Icons.chevron_right_rounded, color: p.textTertiary, size: 20),
          ],
        ),
      ),
    );
  }
}
