import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../l10n/l10n.dart';
import '../../state/charging_insights.dart';

/// Small uppercase tag stating where a value comes from:
/// LIVE / SIMULATED / UNCALIBRATED / STALE / OFFLINE / UNKNOWN, or "≈ Approx."
/// (Run 7: every non-measured value — older ESTIMATE / DEFAULT labels render
/// as "≈ Approx." / "تقريباً").
class DataBadge extends StatelessWidget {
  const DataBadge(this.label, {super.key, required this.color, this.tooltip});

  factory DataBadge.provenance(DataProvenance d, AppPalette p, {Key? key}) => DataBadge(
        d.label,
        key: key,
        color: switch (d) {
          DataProvenance.live => p.positive,
          DataProvenance.simulated => const Color(0xFFB98BFF),
          DataProvenance.unverified || DataProvenance.stale => p.warning,
          DataProvenance.offline || DataProvenance.unknown => p.neutral,
        },
        tooltip: switch (d) {
          DataProvenance.live => 'Measured by the wallbox, fresh',
          DataProvenance.simulated => 'Simulated values — not a real measurement',
          DataProvenance.unverified => 'Real meter, current channel not calibrated against a reference',
          DataProvenance.stale => 'No fresh data — last values shown',
          DataProvenance.offline => 'Wallbox not reachable',
          DataProvenance.unknown => 'Source of the values not reported',
        },
      );

  factory DataBadge.estimate(AppPalette p, {String label = kApproxEn, String? tooltip}) =>
      DataBadge(label, color: p.accent, tooltip: tooltip ?? 'Calculated from measured energy and values you entered');

  /// Backend provenance/freshness strings (REAL, UNVERIFIED, SIMULATED, LIVE, STALE, OFFLINE, UNKNOWN).
  factory DataBadge.wire(String s, AppPalette p) => DataBadge.provenance(
        switch (s) {
          'LIVE' || 'REAL' => DataProvenance.live,
          'SIMULATED' => DataProvenance.simulated,
          'UNVERIFIED' => DataProvenance.unverified,
          'STALE' => DataProvenance.stale,
          'OFFLINE' => DataProvenance.offline,
          _ => DataProvenance.unknown,
        },
        p,
      );

  final String label;
  final Color color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Text(isApproxLabel(label) ? approxLabel(LanguageScope.of(context)) : label, style: TextStyle(color: color, fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
    );
    return tooltip == null ? badge : Tooltip(message: tooltip!, child: badge);
  }
}
