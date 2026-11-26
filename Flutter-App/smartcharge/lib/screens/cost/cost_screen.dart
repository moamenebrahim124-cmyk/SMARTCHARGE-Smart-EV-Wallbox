import 'package:flutter/material.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../egypt/cliff.dart';
import '../../forecast/crossing_forecast.dart';
import '../../l10n/l10n.dart';
import '../egypt/cliff_card.dart';
import '../../models/tariff.dart';
import '../../state/cost_tracker.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../settings/tariff_screen.dart';

/// Electricity cost dashboard: live consumption, price per kWh, cost so far
/// (EGP), estimated monthly bill and the position in the tariff brackets.
class CostScreen extends StatelessWidget {
  const CostScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final cost = context.cost;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: cost,
        builder: (context, _) {
          final s = cost.snapshot;
          return ListView(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.lg, Space.gutter, Space.xxxl),
            children: [
              Row(
                children: [
                  Expanded(child: Text(context.trs('Electricity cost'), style: Theme.of(context).textTheme.headlineMedium)),
                  IconButton(
                    tooltip: context.trs('Tariff settings'),
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () => _openTariff(context),
                  ),
                ],
              ),
              const SizedBox(height: Space.xs),
              Text(_periodLabel(s), style: Theme.of(context).textTheme.bodySmall),
              if (s.householdMonthlyKwh == 0) ...[
                const SizedBox(height: Space.md),
                _HouseholdHint(onTap: () => _openTariff(context)),
              ],
              if (Cliff650.of(s.tariff, monthToDateKwh: s.totalKwh, projectedKwh: s.projectedKwh) case final c? when c.warn) ...[
                const SizedBox(height: Space.md),
                Cliff650Card(cliff: c),
              ],
              SectionHeader(context.trs('Live')),
              _LiveCard(s: s),
              SectionHeader(context.trs('This month')),
              _MonthCard(s: s),
              SectionHeader(context.trs('Estimated monthly bill')),
              _ProjectionCard(s: s),
              const SizedBox(height: Space.md),
              Text(
                s.householdIsApprox
                    ? context.tr('cost.household.approx', {'kwh': LocaleFmt.kwh(context.lang, s.householdMonthlyKwh)})
                    : context.tr(s.householdSource == HouseholdSource.meter ? context.trs('cost.household.meter') : 'cost.household.estimate'),
                key: const Key('cost-household-source'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: Space.sm),
              CliffCard(
                tariff: s.tariff,
                monthToDateKwh: s.totalKwh,
                initialSessionKwh: context.settings.householdProfile.evBatteryKwh ?? context.settings.vehicleCapacityKwh ?? 20,
                sessionIsDefault: context.settings.householdProfile.evBatteryKwh == null && context.settings.vehicleCapacityKwh == null,
                forecast: predictCrossingFromTotal(
                  s.totalKwh,
                  (s.elapsedFraction * s.periodEnd.difference(s.periodStart).inDays).ceil(),
                  s.periodEnd.difference(s.periodStart).inDays,
                ),
              ),
              if (s.nextThresholdKwh != null) ...[
                SectionHeader(context.trs('Next tariff bracket')),
                _NextBracketCard(s: s),
              ],
              SectionHeader(context.trs('Tariff brackets'), trailing: Text(context.trs('EGP / kWh'), style: AppType.overline(context.palette).copyWith(fontSize: 9))),
              _Ladder(s: s),
              const SizedBox(height: Space.md),
              Text(
                '${s.tariff.source.isEmpty ? 'Custom tariff' : s.tariff.source}. '
                'EV energy is measured by the wallbox and recorded by this app; the household share is your monthly '
                'estimate spread over the billing period. Taxes and fees not entered in the tariff are excluded.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    );
  }

  static void _openTariff(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TariffScreen()));

  static String _periodLabel(CostSnapshot s) {
    final days = s.periodEnd.difference(s.periodStart).inDays;
    final day = (s.elapsedFraction * days).floor() + 1;
    final end = s.periodEnd.subtract(const Duration(days: 1));
    return 'Billing period ${s.periodStart.day} ${_mon(s.periodStart)} – ${end.day} ${_mon(end)} · day ${day.clamp(1, days)} of $days';
  }

  static String _mon(DateTime d) => const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1];
}

String _egp(double v) => v.toStringAsFixed(v.abs() >= 1000 ? 0 : 2);
String _kwh(double v) => v.toStringAsFixed(v.abs() >= 100 ? 0 : 1);

Tone _toneFor(int bracket) => switch (bracket) {
      <= 1 => Tone.positive,
      <= 3 => Tone.accent,
      4 => Tone.warning,
      _ => Tone.critical,
    };

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, required this.unit, this.big = false, this.color});
  final String label;
  final String value;
  final String unit;
  final bool big;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: '$label $value $unit',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.trs(label).toUpperCase(), style: AppType.overline(p)),
          const SizedBox(height: Space.xs),
          ValueUnit(
            value: value,
            unit: unit,
            style: (big ? AppType.valueLarge(p) : AppType.valueMedium(p)).copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class _BracketChip extends StatelessWidget {
  const _BracketChip({required this.tariff, required this.index});
  final ElectricityTariff tariff;
  final int index;

  @override
  Widget build(BuildContext context) {
    final c = _toneFor(index).color(context.palette);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: Radii.chip, border: Border.all(color: c.withValues(alpha: 0.5))),
      child: Text('BRACKET ${index + 1} · ${tariff.rangeLabel(index)}',
          style: AppType.overline(context.palette).copyWith(color: c, fontSize: 9.5)),
    );
  }
}

class _LiveCard extends StatelessWidget {
  const _LiveCard({required this.s});
  final CostSnapshot s;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final power = Fmt.power(s.livePowerW);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('Live consumption'), value: s.livePowerW == null ? '0' : power.value, unit: s.livePowerW == null ? 'kW' : power.unit, big: true)),
              Expanded(
                child: _Metric(
                  label: context.trs('Price now'),
                  value: s.ratePerKwh.toStringAsFixed(2),
                  unit: 'EGP/kWh',
                  big: true,
                  color: _toneFor(s.bracketIndex).color(p),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.md),
          _BracketChip(tariff: s.tariff, index: s.bracketIndex),
          const SizedBox(height: Space.md),
          Text(
            s.liveCostPerHourEgp == null
                ? context.trs('Not charging — no EV cost accumulating.')
                : 'Charging costs about ${_egp(s.liveCostPerHourEgp!)} EGP per hour at this power.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (s.sessionKwh != null) ...[
            const SizedBox(height: Space.xs),
            Text('Current session: ${_kwh(s.sessionKwh!)} kWh ≈ ${_egp(s.sessionCostEgp ?? 0)} EGP',
                style: Theme.of(context).textTheme.titleSmall),
          ],
        ],
      ),
    );
  }
}

class _MonthCard extends StatelessWidget {
  const _MonthCard({required this.s});
  final CostSnapshot s;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('Total cost'), value: _egp(s.billSoFarEgp), unit: 'EGP', big: true)),
              Expanded(child: _Metric(label: context.trs('Consumption'), value: _kwh(s.totalKwh), unit: 'kWh', big: true)),
            ],
          ),
          const SizedBox(height: Space.lg),
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('EV charging'), value: _kwh(s.evKwh), unit: 'kWh')),
              Expanded(child: _Metric(label: context.trs('EV share of cost'), value: _egp(s.evCostEgp), unit: 'EGP')),
            ],
          ),
          const SizedBox(height: Space.md),
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('Household (≈)'), value: _kwh(s.householdKwh), unit: 'kWh')),
              Expanded(child: _Metric(label: context.trs('Fixed fees'), value: _egp(s.tariff.monthlyFixedFeeEgp), unit: 'EGP')),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProjectionCard extends StatelessWidget {
  const _ProjectionCard({required this.s});
  final CostSnapshot s;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final moved = s.projectedBracketIndex > s.bracketIndex;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('Estimated bill'), value: _egp(s.projectedBillEgp), unit: 'EGP', big: true, color: p.accent)),
              Expanded(child: _Metric(label: context.trs('Projected use'), value: _kwh(s.projectedKwh), unit: 'kWh', big: true)),
            ],
          ),
          const SizedBox(height: Space.md),
          _BracketChip(tariff: s.tariff, index: s.projectedBracketIndex),
          const SizedBox(height: Space.sm),
          Text(
            moved
                ? 'At the current pace you will move into bracket ${s.projectedBracketIndex + 1}'
                    '${s.projectedImpactEgp > 0 ? ', adding about ${_egp(s.projectedImpactEgp)} EGP to the bill' : ''}.'
                : 'Household estimate plus EV charging extrapolated from this month so far.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _NextBracketCard extends StatelessWidget {
  const _NextBracketCard({required this.s});
  final CostSnapshot s;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = s.tariff;
    final i = s.bracketIndex;
    final lo = i == 0 ? 0.0 : (t.brackets[i - 1].upToKwh ?? 0);
    final hi = s.nextThresholdKwh!;
    final frac = ((s.totalKwh - lo) / (hi - lo)).clamp(0.0, 1.0);
    final warn = (s.remainingKwh ?? 1e9) <= context.settings.bracketWarnKwh;
    final c = warn ? p.warning : p.accent;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _Metric(label: context.trs('Remaining'), value: _kwh(s.remainingKwh!), unit: 'kWh', color: c)),
              Expanded(child: _Metric(label: context.trs('Next tariff'), value: s.nextRatePerKwh!.toStringAsFixed(2), unit: 'EGP/kWh')),
            ],
          ),
          const SizedBox(height: Space.md),
          ClipRRect(
            borderRadius: Radii.chip,
            child: LinearProgressIndicator(value: frac, minHeight: 8, color: c, backgroundColor: p.surfaceSunken),
          ),
          const SizedBox(height: Space.xs),
          Row(
            children: [
              Text('${_kwh(lo)} kWh', style: Theme.of(context).textTheme.bodySmall),
              const Spacer(),
              Text('${_kwh(hi)} kWh', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: Space.sm),
          Text(
            'Crossing ${_kwh(hi)} kWh: the next kWh adds ${_egp(s.crossingCostEgp!)} EGP'
            '${s.crossingCostEgp! > s.nextRatePerKwh! + 0.01 ? ' (the whole month is re-priced)' : ''}.',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ],
      ),
    );
  }
}

class _Ladder extends StatelessWidget {
  const _Ladder({required this.s});
  final CostSnapshot s;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = s.tariff;
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < t.brackets.length; i++) ...[
            if (i > 0) Divider(height: 1, color: p.border),
            Container(
              color: i == s.bracketIndex ? _toneFor(i).color(p).withValues(alpha: 0.08) : null,
              padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
              child: Row(
                children: [
                  SizedBox(width: 22, child: Text('${i + 1}', style: AppType.mono(p))),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.rangeLabel(i), style: Theme.of(context).textTheme.titleSmall),
                        Text(
                          switch (ElectricityTariff.bandOf[i]) {
                            BracketBand.protected => 'Only while the month stays ≤ ${_kwh(t.brackets[1].upToKwh!)} kWh',
                            BracketBand.progressive => 'Progressive from 0 kWh above ${_kwh(t.brackets[1].upToKwh!)} kWh',
                            BracketBand.flat => 'Whole month billed at this rate',
                          },
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (i == s.bracketIndex) Padding(padding: const EdgeInsets.only(right: Space.sm), child: Text(context.trs('NOW'), style: AppType.overline(p).copyWith(color: _toneFor(i).color(p)))),
                  if (i == s.projectedBracketIndex && i != s.bracketIndex)
                    Padding(padding: const EdgeInsets.only(right: Space.sm), child: Text(context.trs('≈'), style: AppType.overline(p))),
                  Text(t.rate(i).toStringAsFixed(2), style: AppType.mono(p).copyWith(fontSize: 14)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HouseholdHint extends StatelessWidget {
  const _HouseholdHint({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: p.accent.withValues(alpha: 0.08),
      borderRadius: Radii.card,
      child: InkWell(
        borderRadius: Radii.card,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Row(
            children: [
              Icon(Icons.home_outlined, color: p.accent),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  'Add your household consumption (kWh/month) — the tariff bracket depends on the whole home, not only the EV.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
