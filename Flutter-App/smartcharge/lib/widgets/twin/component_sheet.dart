import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../common/data_badge.dart';

/// One inspected value with its data-quality tag.
class DetailRow {
  const DetailRow(this.label, this.value, {this.quality});
  final String label;
  final String value;

  /// LIVE / REAL / SIMULATED / ESTIMATED / UNCALIBRATED / STALE / OFFLINE / UNAVAILABLE / YOUR INPUT / COMPUTED
  final String? quality;
}

Color qualityColor(String q, AppPalette p) => switch (q) {
      'LIVE' || 'REAL' => p.positive,
      'SIMULATED' => const Color(0xFFB98BFF),
      'ESTIMATED' || 'COMPUTED' => p.accent,
      'UNCALIBRATED' || 'STALE' => p.warning,
      'YOUR INPUT' => p.textSecondary,
      _ => p.neutral,
    };

/// Bottom sheet for an inspected scene component.
Future<void> showComponentSheet(BuildContext context, {required IconData icon, required String title, required String subtitle,
    required List<DetailRow> rows, String? footnote}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      final p = context.palette;
      final t = Theme.of(context).textTheme;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    color: p.accent.withValues(alpha: 0.1),
                    border: Border.all(color: p.accent.withValues(alpha: 0.35)),
                  ),
                  child: Icon(icon, color: p.accent, size: 20),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: t.titleMedium),
                    Text(subtitle, style: t.bodySmall),
                  ]),
                ),
              ]),
              const SizedBox(height: Space.lg),
              for (final r in rows)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
                  child: Row(children: [
                    Expanded(child: Text(r.label, style: t.bodyMedium?.copyWith(color: p.textSecondary))),
                    Text(r.value, style: AppType.mono(p).copyWith(fontSize: 13, color: p.textPrimary)),
                    if (r.quality != null) ...[
                      const SizedBox(width: Space.sm),
                      DataBadge(r.quality!, color: qualityColor(r.quality!, p)),
                    ],
                  ]),
                ),
              if (footnote != null) ...[
                const SizedBox(height: Space.md),
                Text(footnote, style: t.bodySmall),
              ],
            ],
          ),
        ),
      );
    },
  );
}
