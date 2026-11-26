import 'package:flutter/material.dart';

import '../../screens/simulator/simulation_banner.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../egypt/bill_check.dart';
import '../../l10n/l10n.dart';
import '../../state/app_settings.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';

/// Computed vs actual bill per month (Run 4 Phase A4 / F). Large errors flag
/// the tariff or rule as UNVERIFIED; numbers are never tuned to fit.
class BillCheckScreen extends StatelessWidget {
  const BillCheckScreen({super.key, required this.settings});
  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lang = context.lang;
    final rows = BillCheck.run(settings.householdProfile.bills, settings.billCalculator);
    final unverified = BillCheck.tariffUnverified(rows);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('bc.title'))),
      body: SimulationBannerBody(show: settings.connectionMode == ConnectionMode.simulator, child: ListView(
        padding: const EdgeInsets.all(Space.gutter),
        children: [
          Text(context.tr('bc.intro'), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: Space.md),
          if (rows.isEmpty)
            AppCard(child: Text(context.tr('bc.none'), key: const Key('bc-none')))
          else ...[
            AppCard(
              child: Text(
                context.tr(unverified ? 'bc.unverified' : 'bc.allMatch'),
                key: Key(unverified ? 'bc-unverified' : 'bc-all-match'),
                style: TextStyle(color: unverified ? p.critical : p.positive, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: Space.md),
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              LocaleFmt.month(lang, r.bill.year, r.bill.monthNumber),
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          DataBadge(
                            context.tr('bc.status.${r.status.label}'),
                            color: switch (r.status) {
                              BillCheckStatus.match => p.positive,
                              BillCheckStatus.mismatch => p.critical,
                              _ => p.warning,
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${LocaleFmt.kwh(lang, r.bill.kwh)} · ${context.tr('bc.computed')}: '
                        '${r.computed == null ? '—' : LocaleFmt.egp(lang, r.computed!.totalEgp)}'
                        ' · ${context.tr('bc.actual')}: ${r.bill.amountEgp == null ? '—' : LocaleFmt.egp(lang, r.bill.amountEgp!)}',
                      ),
                      if (r.errorEgp != null)
                        Text(
                          '${context.tr('bc.error')}: ${LocaleFmt.egp(lang, r.errorEgp!)}'
                          ' (${LocaleFmt.number(lang, r.errorPct ?? 0, digits: 1)}%)',
                        ),
                      if (r.computed != null)
                        Text(
                          '${context.tr('bc.table')}: ${r.computed!.version.id} — ${r.computed!.version.verification.label}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      )),
    );
  }
}
