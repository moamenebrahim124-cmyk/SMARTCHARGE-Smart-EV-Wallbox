import 'package:flutter/material.dart';

import '../core/theme/app_palette.dart';
import '../core/theme/app_typography.dart';
import '../core/theme/tokens.dart';
import '../widgets/common/surfaces.dart';
import 'twin_sim_comparison.dart';

/// Expected (Digital Twin) vs simulated (virtual wallbox) for one session.
/// Display only — every number comes from [TwinSimComparison].
class TwinSimComparisonCard extends StatelessWidget {
  const TwinSimComparisonCard({super.key, required this.comparison});
  final TwinSimComparison comparison;

  static String _num(double? v, int d) => v == null ? '—' : v.toStringAsFixed(d);
  static String _time(DateTime? t) =>
      t == null ? '—' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = comparison;
    final small = Theme.of(context).textTheme.bodySmall;
    TableRow row(List<String> cells, {bool head = false, Color? last}) => TableRow(children: [
          for (var i = 0; i < cells.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(
                cells[i],
                textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                style: head
                    ? AppType.overline(p)
                    : TextStyle(
                        fontSize: 12.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: i == cells.length - 1 ? (last ?? p.textPrimary) : p.textPrimary,
                        fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w500,
                      ),
              ),
            ),
        ]);
    Color tone(double? pct) => pct == null || pct.abs() < 2 ? p.positive : (pct.abs() < 10 ? p.warning : p.critical);

    return AppCard(
      key: const Key('twin-sim-comparison'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.compare_arrows_rounded, color: p.accent, size: 20),
            const SizedBox(width: Space.sm),
            Expanded(child: Text('Twin prediction vs simulation', style: Theme.of(context).textTheme.titleSmall)),
          ]),
          const SizedBox(height: Space.xs),
          Text(
            c.basis == ComparisonBasis.target
                ? 'Session ${c.summary.sessionId}: target reached — full sessions compared.'
                : 'Session ${c.summary.sessionId}: compared at the same elapsed time (${c.summary.isActive ? 'running' : 'ended before target'}).',
            style: small,
          ),
          const SizedBox(height: Space.sm),
          Table(
            columnWidths: const {0: FlexColumnWidth(1.25), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1), 3: FlexColumnWidth(0.9)},
            children: [
              row(['METRIC', 'TWIN', 'SIMULATED', 'Δ'], head: true),
              for (final m in c.metrics)
                row([
                  '${m.metric} (${m.unit})',
                  _num(m.expected, m.decimals),
                  _num(m.simulated, m.decimals),
                  m.deltaPct == null ? '—' : '${m.deltaPct! >= 0 ? '+' : ''}${m.deltaPct!.toStringAsFixed(1)} %',
                ], last: tone(m.deltaPct)),
              row(['Completion', _time(c.completionExpected), _time(c.completionSimulated), '']),
            ],
          ),
          const SizedBox(height: Space.md),
          Text('WHY IT DIFFERS', style: AppType.overline(p)),
          const SizedBox(height: Space.xs),
          for (final e in c.explanations)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 62, child: Text(e.metric.toUpperCase(), style: AppType.overline(p).copyWith(fontSize: 9))),
                Expanded(child: Text(e.text, style: const TextStyle(fontSize: 12.5))),
              ]),
            ),
          const SizedBox(height: Space.sm),
          Text('TWIN ASSUMPTIONS', style: AppType.overline(p)),
          const SizedBox(height: Space.xs),
          for (final a in c.forecast.assumptions) Text('• $a', style: small),
        ],
      ),
    );
  }
}
