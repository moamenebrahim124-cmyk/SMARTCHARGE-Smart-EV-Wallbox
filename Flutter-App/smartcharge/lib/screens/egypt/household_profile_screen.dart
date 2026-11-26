import 'package:flutter/material.dart';

import '../../screens/simulator/simulation_banner.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../egypt/approx_household.dart';
import '../../egypt/household_profile.dart';
import '../../l10n/l10n.dart';
import '../../models/tariff_versions.dart';
import '../../state/app_settings.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';

/// Fills edge_ai/config/egypt_household_profile.json from the phone (Run 4 Phase F):
/// bills, meter readings, ACs, water heater, battery capacity — with validation.
/// Empty fields stay empty; consumers use the ≈ default shown next to them (Run 7).
class HouseholdProfileScreen extends StatefulWidget {
  const HouseholdProfileScreen({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<HouseholdProfileScreen> createState() => _HouseholdProfileScreenState();
}

class _HouseholdProfileScreenState extends State<HouseholdProfileScreen> {
  late HouseholdProfile _p = widget.settings.householdProfile;
  final _fee = TextEditingController();
  final _coded = TextEditingController();
  final _residents = TextEditingController();
  final _heaterKw = TextEditingController();
  final _battery = TextEditingController();
  final _charger = TextEditingController();
  List<String> _errors = const [];

  @override
  void initState() {
    super.initState();
    String f(num? v) => v == null ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v');
    _fee.text = f(_p.serviceFeeEgp);
    _coded.text = f(_p.codedRateEgp);
    _residents.text = f(_p.residents);
    _heaterKw.text = f(_p.waterHeaterKw);
    _battery.text = f(_p.evBatteryKwh);
    _charger.text = f(_p.chargerSettingA);
  }

  @override
  void dispose() {
    for (final c in [_fee, _coded, _residents, _heaterKw, _battery, _charger]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _num(String s) => s.trim().isEmpty ? null : double.tryParse(s.trim().replaceAll('٫', '.'));

  HouseholdProfile _collect() => HouseholdProfile(
    city: _p.city,
    latitude: _p.latitude,
    longitude: _p.longitude,
    meterType: _p.meterType,
    bills: _p.bills,
    meterReadings: _p.meterReadings,
    serviceFeeEgp: _num(_fee.text),
    codedRateEgp: _num(_coded.text),
    residents: _num(_residents.text)?.round(),
    airConditioners: _p.airConditioners,
    waterHeaterPresent: _p.waterHeaterPresent,
    waterHeaterKw: _num(_heaterKw.text),
    evBatteryKwh: _num(_battery.text),
    chargerSettingA: _num(_charger.text),
  );

  void _save() {
    final p = _collect();
    final errs = p.validate();
    setState(() => _errors = errs);
    if (errs.isNotEmpty) return;
    widget.settings.householdProfile = p;
    _p = p;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('hp.saved'))));
  }

  Future<void> _export() async {
    await Clipboard.setData(ClipboardData(text: _collect().toJsonString(pretty: true)));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('hp.exported'))));
  }

  Future<void> _addBill() async {
    final r = await _dialog(context.tr('hp.addBill'), [context.tr('hp.month'), context.tr('hp.kwh'), context.tr('hp.amount')]);
    if (r == null) return;
    final kwh = _num(r[1]);
    if (kwh == null) return;
    setState(
      () => _p = _p.copyWith(
        bills: [
          ..._p.bills,
          BillEntry(month: r[0].trim(), kwh: kwh, amountEgp: _num(r[2])),
        ],
      ),
    );
  }

  Future<void> _addReading() async {
    final r = await _dialog(context.tr('hp.addReading'), [context.tr('hp.readingDate'), context.tr('hp.readingKwh')]);
    if (r == null) return;
    final d = DateTime.tryParse(r[0].trim());
    final v = _num(r[1]);
    if (d == null || v == null) return;
    setState(
      () => _p = _p.copyWith(
        meterReadings: [
          ..._p.meterReadings,
          MeterReading(date: d, readingKwh: v),
        ],
      ),
    );
  }

  Future<void> _addAc() async {
    var hp = 1.5;
    var inv = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(context.tr('hp.addAc')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<double>(
                value: hp,
                isExpanded: true,
                items: [
                  for (final v in const [1.0, 1.5, 2.25, 3.0, 4.0, 5.0])
                    DropdownMenuItem(value: v, child: Text('$v ${context.tr('hp.acHp')}')),
                ],
                onChanged: (v) => set(() => hp = v ?? hp),
              ),
              SwitchListTile(value: inv, title: Text(context.tr('hp.inverter')), onChanged: (v) => set(() => inv = v)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('×')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (ok == true) {
      setState(
        () => _p = _p.copyWith(
          airConditioners: [
            ..._p.airConditioners,
            AirConditioner(hp: hp, inverter: inv),
          ],
        ),
      );
    }
  }

  Future<List<String>?> _dialog(String title, List<String> labels) {
    final ctrls = [for (final _ in labels) TextEditingController()];
    return showDialog<List<String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++)
              TextField(
                controller: ctrls[i],
                decoration: InputDecoration(labelText: labels[i]),
                keyboardType: i == 0 ? TextInputType.datetime : TextInputType.number,
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('×')),
          FilledButton(onPressed: () => Navigator.pop(ctx, [for (final c in ctrls) c.text]), child: const Text('OK')),
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String label, {String? key, String? approx}) => Padding(
    padding: const EdgeInsets.only(bottom: Space.sm),
    child: TextField(
      key: key == null ? null : Key(key),
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
          labelText: label,
          helperText: c.text.trim().isEmpty ? '${context.tr('badge.default')}${approx == null ? '' : ': $approx'}' : null),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lang = context.lang;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('hp.title')),
        actions: [IconButton(tooltip: context.tr('hp.export'), icon: const Icon(Icons.copy_all_rounded), onPressed: _export)],
      ),
      body: SimulationBannerBody(show: widget.settings.connectionMode == ConnectionMode.simulator, child: ListView(
        padding: const EdgeInsets.all(Space.gutter),
        children: [
          Text(context.tr('hp.intro'), style: Theme.of(context).textTheme.bodySmall),
          if (_errors.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm),
              child: Text(
                context.tr('hp.invalid', {'errors': _errors.map((e) => context.tr('val.$e')).join('، ')}),
                key: const Key('hp-errors'),
                style: TextStyle(color: p.critical),
              ),
            ),
          const SizedBox(height: Space.md),
          SectionHeader(context.tr('hp.meterType')),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final m in MeterType.values)
                ChoiceChip(
                  label: Text(context.tr('hp.meter.${m.wire}')),
                  selected: _p.meterType == m,
                  onSelected: (_) => setState(() => _p = HouseholdProfile.fromJson({..._p.toJson(), 'meter_type': m.wire})),
                ),
            ],
          ),
          if (_p.meterType == null) DataBadge(context.tr('badge.default'), color: p.warning),
          const SizedBox(height: Space.md),
          if (_p.meterType == MeterType.coded) _field(_coded, context.tr('hp.codedRate')),
          _field(_fee, context.tr('hp.serviceFee'), key: 'hp-fee', approx: LocaleFmt.egp(lang, widget.settings.fixedChargesEgp)),
          _field(_residents, context.tr('hp.residents'), key: 'hp-residents', approx: LocaleFmt.number(lang, ApproxHousehold.residents.toDouble())),
          SectionHeader(context.tr('hp.acs')),
          for (var i = 0; i < _p.airConditioners.length; i++)
            ListTile(
              dense: true,
              leading: const Icon(Icons.ac_unit_rounded),
              title: Text(
                '${LocaleFmt.number(lang, _p.airConditioners[i].hp, digits: 2)} ${context.tr('hp.acHp')}'
                '${_p.airConditioners[i].inverter ? ' · ${context.tr('hp.inverter')}' : ''}',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: () => setState(() => _p = _p.copyWith(airConditioners: [..._p.airConditioners]..removeAt(i))),
              ),
            ),
          if (_p.airConditioners.isEmpty) DataBadge('${context.tr('badge.default')}: ${ApproxHousehold.airConditioners}', color: p.warning),
          TextButton.icon(onPressed: _addAc, icon: const Icon(Icons.add_rounded), label: Text(context.tr('hp.addAc'))),
          SectionHeader(context.tr('hp.heater')),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final v in const [true, false])
                ChoiceChip(
                  label: Text(context.tr(v ? 'hp.yes' : 'hp.no')),
                  selected: _p.waterHeaterPresent == v,
                  onSelected: (_) => setState(
                    () => _p = HouseholdProfile.fromJson({
                      ..._p.toJson(),
                      'electric_water_heater': {'present': v, 'kw': _p.waterHeaterKw},
                    }),
                  ),
                ),
            ],
          ),
          if (_p.waterHeaterPresent == true) _field(_heaterKw, context.tr('hp.heaterKw'), approx: LocaleFmt.number(lang, ApproxHousehold.waterHeaterKw, digits: 1)),
          const SizedBox(height: Space.sm),
          _field(_battery, context.tr('hp.battery'), key: 'hp-battery', approx: LocaleFmt.kwh(lang, ApproxHousehold.evBatteryKwh)),
          _field(_charger, context.tr('hp.charger'), approx: '${LocaleFmt.number(lang, ApproxHousehold.chargerSettingA)} A'),
          SectionHeader(context.tr('hp.bills')),
          for (var i = 0; i < _p.bills.length; i++)
            ListTile(
              dense: true,
              title: Text(LocaleFmt.month(lang, _p.bills[i].year, _p.bills[i].monthNumber)),
              subtitle: Text(
                '${LocaleFmt.kwh(lang, _p.bills[i].kwh)}'
                '${_p.bills[i].amountEgp == null ? '' : ' · ${LocaleFmt.egp(lang, _p.bills[i].amountEgp!)}'}',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: () => setState(() => _p = _p.copyWith(bills: [..._p.bills]..removeAt(i))),
              ),
            ),
          TextButton.icon(
            key: const Key('hp-add-bill'),
            onPressed: _addBill,
            icon: const Icon(Icons.add_rounded),
            label: Text(context.tr('hp.addBill')),
          ),
          SectionHeader(context.tr('hp.readings')),
          for (var i = 0; i < _p.meterReadings.length; i++)
            ListTile(
              dense: true,
              title: Text(LocaleFmt.date(lang, _p.meterReadings[i].date)),
              subtitle: Text(LocaleFmt.kwh(lang, _p.meterReadings[i].readingKwh, digits: 1)),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: () => setState(() => _p = _p.copyWith(meterReadings: [..._p.meterReadings]..removeAt(i))),
              ),
            ),
          TextButton.icon(onPressed: _addReading, icon: const Icon(Icons.add_rounded), label: Text(context.tr('hp.addReading'))),
          const SizedBox(height: Space.lg),
          FilledButton(key: const Key('hp-save'), onPressed: _save, child: Text(context.tr('hp.save'))),
        ],
      )),
    );
  }
}
