import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../egypt/cliff.dart';
import '../../forecast/crossing_forecast.dart';
import '../../l10n/l10n.dart';
import '../../models/tariff.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';

/// Segment-cliff warning (Run 4 Phase A3/F): how much a planned charge raises
/// this month's bill, and how much can be charged before the next boundary.
/// Advises only on HOW MUCH to charge (no time-of-use pricing in Egypt).
class CliffCard extends StatefulWidget {
  const CliffCard({
    super.key,
    required this.tariff,
    required this.monthToDateKwh,
    required this.initialSessionKwh,
    this.sessionIsDefault = false,
    this.forecast,
  });

  final ElectricityTariff tariff;
  final double monthToDateKwh;
  final double initialSessionKwh;

  /// The planned amount is a default (no battery capacity entered).
  final bool sessionIsDefault;
  final CrossingForecast? forecast;

  @override
  State<CliffCard> createState() => _CliffCardState();
}

class _CliffCardState extends State<CliffCard> {
  late double _kwh = widget.initialSessionKwh.clamp(1, 100).toDouble();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lang = context.lang;
    final a = CliffAnalysis.of(widget.tariff, monthToDateKwh: widget.monthToDateKwh, sessionKwh: _kwh);
    String egp(double v) => LocaleFmt.egp(lang, v);
    String kwh(double v) => LocaleFmt.kwh(lang, v);
    final f = widget.forecast;
    return AppCard(
      key: const Key('cliff-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(a.isCliff ? Icons.warning_amber_rounded : Icons.stairs_rounded, color: a.isCliff ? p.warning : p.accent),
              const SizedBox(width: Space.sm),
              Expanded(child: Text(context.tr('cliff.title'), style: Theme.of(context).textTheme.titleSmall)),
              DataBadge(context.tr('badge.estimate'), color: p.accent),
            ],
          ),
          const SizedBox(height: Space.sm),
          if (a.crossesBoundary) ...[
            Text(
              context.tr('cliff.warn', {'boundary': kwh(a.boundariesCrossed.last), 'cost': egp(a.sessionCostEgp)}),
              key: const Key('cliff-warning-text'),
              style: TextStyle(fontWeight: FontWeight.w700, color: a.isCliff ? p.warning : null),
            ),
            Text(context.tr('cliff.detail', {'naive': egp(a.atCurrentRateEgp), 'extra': egp(a.cliffExtraEgp)})),
          ] else
            Text(context.tr('cliff.ok', {'kwh': kwh(_kwh)}), key: const Key('cliff-ok-text')),
          if (a.nextBoundaryKwh != null)
            Text(context.tr('cliff.advice', {'boundary': kwh(a.nextBoundaryKwh!), 'left': kwh(a.kwhToNextBoundary!)}))
          else
            Text(context.tr('cliff.top', {'rate': egp(widget.tariff.marginalRate(widget.monthToDateKwh))})),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Text('${context.tr('cliff.plan')}: ${kwh(_kwh)}'),
              if (widget.sessionIsDefault) ...[const SizedBox(width: 6), DataBadge(context.tr('badge.default'), color: p.warning)],
            ],
          ),
          Slider(value: _kwh, min: 1, max: 100, divisions: 99, onChanged: (v) => setState(() => _kwh = v)),
          if (f != null && f.nextBoundary != null)
            Text(
              '${context.tr('cost.forecast')}: ${kwh(f.predictedKwh)} (${kwh(f.lowKwh)}–${kwh(f.highKwh)}) · '
              '${context.tr('cost.pExceed', {'boundary': kwh(f.nextBoundary!), 'p': '${LocaleFmt.number(lang, 100 * f.pExceed[f.nextBoundary!]!)}%'})}',
              key: const Key('cliff-forecast'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: 4),
          Text(context.tr('cliff.noTou'), style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// Run 7: month-level 650 kWh cliff warning with the ≈ EGP impact (Cost tab).
class Cliff650Card extends StatelessWidget {
  const Cliff650Card({super.key, required this.cliff});
  final Cliff650 cliff;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lang = context.lang;
    String egp(double v) => LocaleFmt.egp(lang, v);
    String kwh(double v) => LocaleFmt.kwh(lang, v);
    final c = cliff;
    return AppCard(
      key: const Key('cliff650-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.warning_amber_rounded, color: c.exceeds ? p.critical : p.warning),
            const SizedBox(width: Space.sm),
            Expanded(child: Text(context.tr('cliff650.title'), style: Theme.of(context).textTheme.titleSmall)),
            DataBadge(context.tr('badge.estimate'), color: p.accent),
          ]),
          const SizedBox(height: Space.sm),
          Text(
            c.exceeds
                ? context.tr('cliff650.over', {'projected': kwh(c.projectedKwh), 'rate': egp(c.flatRateEgp), 'extra': egp(c.extraEgp)})
                : context.tr('cliff650.near', {'projected': kwh(c.projectedKwh), 'rate': egp(c.flatRateEgp)}),
            key: const Key('cliff650-text'),
            style: TextStyle(fontWeight: FontWeight.w700, color: c.exceeds ? p.critical : p.warning),
          ),
          Text(context.tr('cliff650.jump', {'jump': egp(c.jumpEgp), 'left': kwh(c.headroomKwh)}), key: const Key('cliff650-jump')),
        ],
      ),
    );
  }
}
