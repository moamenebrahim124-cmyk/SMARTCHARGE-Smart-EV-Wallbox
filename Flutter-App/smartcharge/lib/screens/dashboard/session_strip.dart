import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/surfaces.dart';
import '../sessions/session_detail_screen.dart';

/// Session energy (prominent) + duration + average power.
class SessionStrip extends StatelessWidget {
  const SessionStrip({super.key, required this.controller});

  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ChargingSession?>(
      valueListenable: controller.activeSession,
      builder: (context, active, _) {
        final last = controller.sessions.isEmpty ? null : controller.sessions.first;
        final showLast = active == null && controller.chargingStatus == ChargingStatus.completed && last != null;
        final s = active ?? (showLast ? last : null);
        if (s == null) return _Empty(last: last);
        final p = context.palette;
        final e = Fmt.energy(s.energyMeasured ? s.energyWh : null);
        return AppCard(
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => SessionDetailScreen(sessionId: s.sessionId, initial: s),
          )),
          semanticLabel: 'Session energy ${e.value} ${e.unit}, duration ${Fmt.duration(s.duration())}. Open session details.',
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, Space.lg),
          child: ExcludeSemantics(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  flex: 11,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(active != null ? 'SESSION ENERGY' : 'LAST SESSION', style: AppType.overline(p)),
                      const SizedBox(height: Space.sm),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            AnimatedNumber(
                              value: s.energyWh / 1000,
                              format: (v) => s.energyMeasured ? v.toStringAsFixed(2) : '—',
                              style: AppType.valueLarge(p).copyWith(fontSize: 34),
                            ),
                            const SizedBox(width: 4),
                            Text('kWh', style: AppType.unit(p)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  flex: 8,
                  child: _Mini(label: context.trs('DURATION'), value: Fmt.clock(s.duration())),
                ),
                Expanded(
                  flex: 8,
                  child: _Mini(label: context.trs('AVG POWER'), value: '${(s.averagePowerW / 1000).toStringAsFixed(2)} kW'),
                ),
                Icon(Icons.chevron_right_rounded, color: p.textTertiary, size: 20),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Mini extends StatelessWidget {
  const _Mini({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppType.overline(p), maxLines: 1),
        const SizedBox(height: Space.sm),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(value, style: AppType.valueSmall(p)),
        ),
        const SizedBox(height: 3),
      ],
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({this.last});
  final ChargingSession? last;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      child: Row(
        children: [
          Icon(Icons.timelapse_rounded, color: p.textTertiary, size: 22),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.trs('No active session'), style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(
                  last == null
                      ? context.trs('Session energy appears here while charging.')
                      : 'Last session: ${last!.energyMeasured ? Fmt.kwh(last!.energyWh) : 'energy not measured'} · ${Fmt.relativeDay(last!.startTime)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
