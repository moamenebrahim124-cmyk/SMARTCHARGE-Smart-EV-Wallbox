import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'package:flutter/services.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/tariff.dart';
import '../../state/app_settings.dart';
import '../simulator/simulation_banner.dart';
import '../../widgets/common/surfaces.dart';

/// Edits the electricity tariff brackets and the cost-estimate inputs.
class TariffScreen extends StatefulWidget {
  const TariffScreen({super.key});

  @override
  State<TariffScreen> createState() => _TariffScreenState();
}

class _TariffScreenState extends State<TariffScreen> {
  final _limits = List.generate(6, (_) => TextEditingController());
  final _rates = List.generate(7, (_) => TextEditingController());
  final _fee = TextEditingController();
  final _household = TextEditingController();
  final _warn = TextEditingController();
  int _billingDay = 1;
  TierRule _rule = TierRule.egyptBands;
  String? _error;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    final s = context.settings;
    _fill(s.tariff);
    _household.text = _num(s.householdKwhPerMonth);
    _warn.text = _num(s.bracketWarnKwh);
    _billingDay = s.billingStartDay;
  }

  void _fill(ElectricityTariff t) {
    for (var i = 0; i < 6; i++) {
      _limits[i].text = _num(t.brackets[i].upToKwh!);
    }
    for (var i = 0; i < 7; i++) {
      _rates[i].text = t.brackets[i].ratePerKwh.toStringAsFixed(2);
    }
    _fee.text = _num(t.monthlyFixedFeeEgp);
    _rule = t.rule;
  }

  static String _num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  @override
  void dispose() {
    for (final c in [..._limits, ..._rates, _fee, _household, _warn]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    double? p(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));
    final brackets = <TariffBracket>[];
    for (var i = 0; i < 7; i++) {
      final rate = p(_rates[i]);
      final upper = i < 6 ? p(_limits[i]) : null;
      if (rate == null || (i < 6 && upper == null)) {
        setState(() => _error = 'Bracket ${i + 1}: enter a number');
        return;
      }
      brackets.add(TariffBracket(upToKwh: upper, ratePerKwh: rate));
    }
    final settings = context.settings;
    final current = settings.tariff;
    final fee = _fee.text.trim().isEmpty ? 0.0 : (p(_fee) ?? -1);
    var t = ElectricityTariff(brackets: brackets, monthlyFixedFeeEgp: fee, source: current.source, rule: _rule);
    final err = t.validate();
    final house = p(_household);
    final warn = p(_warn);
    if (err != null || house == null || house < 0 || warn == null || warn < 1) {
      setState(() => _error = err ?? 'Household kWh must be ≥ 0 and the warning margin ≥ 1 kWh');
      return;
    }
    if (t != settings.defaultTariff) {
      t = t.copyWith(source: t == current ? current.source : 'Custom tariff (edited in the app)');
      settings.tariff = t;
    } else {
      settings.resetTariff();
    }
    settings
      ..householdKwhPerMonth = house
      ..bracketWarnKwh = warn
      ..billingStartDay = _billingDay;
    setState(() => _error = null);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.trs('Tariff saved'))));
    Navigator.of(context).maybePop();
  }

  void _reset() {
    setState(() {
      _fill(context.settings.defaultTariff);
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final number = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];
    Widget field(TextEditingController c, String label, {String? suffix, Key? key}) => TextField(
      key: key,
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: number,
      decoration: InputDecoration(labelText: label, suffixText: suffix, isDense: true),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(context.trs('Electricity tariff')),
        actions: [TextButton(onPressed: _save, child: Text(context.trs('SAVE')))],
      ),
      body: SimulationBannerBody(show: context.settings.connectionMode == ConnectionMode.simulator, child: ListView(
        padding: const EdgeInsets.fromLTRB(Space.gutter, Space.md, Space.gutter, Space.xxxl),
        children: [
          Text(
            'Defaults: EgyptERA residential tariff effective August 2026. Up to the bracket-2 limit only brackets 1–2 '
            'apply; above it billing restarts at bracket 3 from 0 kWh; above the bracket-5 limit the whole month is '
            'billed at the bracket 6 or 7 rate.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SectionHeader('Brackets'),
          AppCard(
            child: Column(
              children: [
                for (var i = 0; i < 7; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Space.xs),
                    child: Row(
                      children: [
                        SizedBox(width: 26, child: Text('${i + 1}', style: AppType.mono(p))),
                        Expanded(
                          child: i < 6
                              ? field(_limits[i], 'Up to', suffix: 'kWh', key: Key('limit$i'))
                              : InputDecorator(
                                  decoration: InputDecoration(labelText: context.trs('Up to'), isDense: true),
                                  child: Text(context.trs('no limit'), style: Theme.of(context).textTheme.bodyMedium),
                                ),
                        ),
                        const SizedBox(width: Space.md),
                        Expanded(
                          child: field(_rates[i], context.trs('Price'), suffix: 'EGP/kWh', key: Key('rate$i')),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: Space.sm),
                field(_fee, context.trs('Fixed monthly fee (optional)'), suffix: 'EGP', key: const Key('fee')),
                const SizedBox(height: Space.md),
                DropdownButtonFormField<TierRule>(
                  key: const Key('tierRule'),
                  initialValue: _rule,
                  decoration: InputDecoration(labelText: context.trs('How brackets are applied'), isDense: true),
                  items: [for (final r in TierRule.values) DropdownMenuItem(value: r, child: Text(r.label))],
                  onChanged: (v) => setState(() => _rule = v ?? TierRule.egyptBands),
                ),
              ],
            ),
          ),
          const SectionHeader('Your home'),
          AppCard(
            child: Column(
              children: [
                field(_household, context.trs('Household use besides the EV'), suffix: 'kWh/month', key: const Key('household')),
                const SizedBox(height: Space.md),
                field(_warn, context.trs('Warn before a higher bracket'), suffix: 'kWh', key: const Key('warn')),
                const SizedBox(height: Space.md),
                DropdownButtonFormField<int>(
                  initialValue: _billingDay,
                  decoration: InputDecoration(labelText: context.trs('Billing period starts on day'), isDense: true),
                  items: [for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text('$d'))],
                  onChanged: (v) => setState(() => _billingDay = v ?? 1),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.md),
            Text(
              _error!,
              style: TextStyle(color: p.critical, fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(height: Space.lg),
          FilledButton(onPressed: _save, child: Text(context.trs('Save tariff'))),
          const SizedBox(height: Space.sm),
          OutlinedButton(onPressed: _reset, child: Text(context.trs('Reset to EgyptERA Aug 2026'))),
        ],
      )),
    );
  }
}
