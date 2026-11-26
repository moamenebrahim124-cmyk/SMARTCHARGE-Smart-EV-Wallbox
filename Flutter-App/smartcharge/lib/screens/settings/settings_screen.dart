import 'package:flutter/material.dart';
import '../../domain/undervoltage_policy.dart';

import '../../l10n/l10n.dart';
import '../../models/tariff_versions.dart';
import '../egypt/bill_check_screen.dart';
import '../egypt/household_profile_screen.dart';

import '../../core/constants/brand.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../state/app_settings.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/segmented_tabs.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../demo/demo_tour_screen.dart';
import '../edge_ai/edge_ai_screen.dart';
import '../shell/app_shell.dart';
import 'about_screen.dart';
import 'calibration_screen.dart';
import 'connection_screen.dart';
import 'settings_widgets.dart';
import 'tariff_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wallbox;
    final settings = context.settings;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: Listenable.merge([c, settings]),
        builder: (context, _) {
          final s = c.status;
          final live = c.isLive;
          return ListView(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.lg, Space.gutter, Space.xxxl),
            children: [
              Text(context.tr('settings.title'), style: Theme.of(context).textTheme.headlineMedium),

              // ── Wallbox
              SettingsGroup(title: context.tr('settings.wallbox'), children: [
                SettingsTile(
                  icon: Icons.drive_file_rename_outline_rounded,
                  title: context.trs('Wallbox name'),
                  value: live ? s.name : '—',
                  onTap: live ? () => _rename(context, c) : null,
                ),
                SettingsTile(icon: Icons.tag_rounded, title: context.trs('Device ID'), value: live ? s.deviceId : '—'),
                SettingsTile(
                  icon: Icons.wifi_tethering_rounded,
                  title: context.trs('Connection'),
                  value: switch (settings.connectionMode) {
                      ConnectionMode.simulator => context.trs('Simulator'),
                      ConnectionMode.esp32 => settings.esp32Host,
                      ConnectionMode.remote => 'Remote · internet',
                    },
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ConnectionScreen())),
                ),
                SettingsTile(icon: Icons.memory_rounded, title: context.trs('Firmware version'), value: live ? s.firmwareVersion : '—'),
              ]),

              // ── Vehicle (user-entered)
              SettingsGroup(
                title: context.tr('settings.vehicle'),
                footer: 'Entered by you. The wallbox cannot read the car, so battery %, range and time estimates '
                    'are calculated from the measured energy and these values, and are labelled as estimates.',
                children: [
                  SettingsTile(
                    icon: Icons.battery_full_rounded,
                    title: context.trs('Usable battery capacity'),
                    value: settings.vehicleCapacityKwh == null ? context.trs('Not set') : '${settings.vehicleCapacityKwh!.toStringAsFixed(1)} kWh',
                    onTap: () => _editNumber(context, 'Usable battery capacity', 'kWh', settings.vehicleCapacityKwh, 1, 250,
                        (v) => settings.vehicleCapacityKwh = v),
                  ),
                  SettingsTile(
                    icon: Icons.route_rounded,
                    title: context.trs('Driving efficiency'),
                    value: settings.vehicleKmPerKwh == null ? context.trs('Not set') : '${settings.vehicleKmPerKwh!.toStringAsFixed(1)} km/kWh',
                    onTap: () => _editNumber(context, 'Driving efficiency', 'km/kWh', settings.vehicleKmPerKwh, 1, 15,
                        (v) => settings.vehicleKmPerKwh = v),
                  ),
                  SettingsTile(
                    icon: Icons.electric_bolt_outlined,
                    title: context.trs('Charging efficiency'),
                    value: settings.chargingEfficiencyPct == null ? '90 % (assumed)' : '${settings.chargingEfficiencyPct!.toStringAsFixed(0)} %',
                    onTap: () => _editNumber(context, 'Wall-to-battery efficiency', '%', settings.chargingEfficiencyPct, 50, 100,
                        (v) => settings.chargingEfficiencyPct = v),
                  ),
                ],
              ),

              // ── Charging
              SettingsGroup(
                title: context.tr('settings.charging'),
                footer: 'This wallbox switches the outlet through a contactor and has no pilot signal, so it cannot '
                    'throttle the vehicle. The ESP32 stops the session if RMS current exceeds the limit.',
                children: [
                  _CurrentLimitTile(controller: c),
                  SettingsTile(
                    icon: Icons.sensors_rounded,
                    title: context.trs('Current transformer'),
                    subtitle: live && s.ctModel != null
                        ? '${s.ctModel!.wire} · ${s.ctModel!.description}'
                        : context.trs('SCT-013 variant fitted in the wallbox'),
                    onTap: live ? () => _pickCt(context, c) : null,
                  ),
                  SettingsTile(
                    key: const Key('settings-calibration'),
                    icon: Icons.tune_outlined,
                    title: context.trs('Sensor & calibration'),
                    subtitle: context.trs('EV CT model, scale, noise floor, calibration status'),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => CalibrationScreen(
                        ctModel: live ? s.ctModel : null,
                        currentCalibrated: live && (s.currentCalibrated ?? false),
                        sensors: live ? s.sensors : null,
                        simulation: s.measurementSource == 'SIMULATED' && s.deviceId == 'SIM-WB',
                      ),
                    )),
                  ),
                  _AutoStopTile(controller: c, settings: settings),
                  _UndervoltageTile(controller: c),
                ],
              ),

              // ── Notifications
              SettingsGroup(
                title: context.tr('settings.notifications'),
                footer: 'Shown as in-app alerts while the app is open.',
                children: [
                  for (final k in AlertKind.values)
                    SettingsTile(
                      icon: switch (k) {
                        AlertKind.chargingStarted => Icons.bolt_rounded,
                        AlertKind.chargingStopped => Icons.stop_circle_outlined,
                        AlertKind.gridFailure => Icons.power_off_rounded,
                        AlertKind.gridRestored => Icons.power_rounded,
                        AlertKind.faults => Icons.error_outline_rounded,
                        AlertKind.tariff => Icons.price_change_outlined,
                      },
                      title: switch (k) {
                        AlertKind.chargingStarted => 'Charging started',
                        AlertKind.chargingStopped => 'Charging stopped',
                        AlertKind.gridFailure => 'Grid failure',
                        AlertKind.gridRestored => 'Grid restored',
                        AlertKind.faults => 'Fault notifications',
                        AlertKind.tariff => 'Tariff bracket warnings',
                      },
                      trailing: Switch(value: settings.alertEnabled(k), onChanged: (v) => settings.setAlert(k, v)),
                    ),
                ],
              ),

              // ── Egyptian household (Run 4)
              SettingsGroup(title: context.tr('settings.egypt'), children: [
                SettingsTile(
                  key: const Key('settings-language'),
                  icon: Icons.translate_rounded,
                  title: context.tr('settings.language'),
                  subtitle: context.tr('settings.language.sub'),
                  trailing: SegmentedButton<AppLanguage>(
                    segments: [for (final l in AppLanguage.values) ButtonSegment(value: l, label: Text(l.nativeName))],
                    selected: {settings.language},
                    showSelectedIcon: false,
                    onSelectionChanged: (v) => settings.language = v.first,
                  ),
                ),
                SettingsTile(
                  key: const Key('settings-household'),
                  icon: Icons.home_work_outlined,
                  title: context.tr('settings.household'),
                  subtitle: context.tr('settings.household.sub'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HouseholdProfileScreen(settings: settings))),
                ),
                SettingsTile(
                  key: const Key('settings-bill-check'),
                  icon: Icons.receipt_long_outlined,
                  title: context.tr('settings.billCheck'),
                  subtitle: context.tr('settings.billCheck.sub'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BillCheckScreen(settings: settings))),
                ),
                SettingsTile(
                  icon: Icons.table_chart_outlined,
                  title: context.tr('settings.tariffVersion'),
                  subtitle: settings.tariffVersionOverride == null
                      ? context.tr('settings.tariffVersion.auto')
                      : '${settings.tariffVersionOverride!.id} — ${settings.tariffVersionOverride!.verification.label}',
                  onTap: () => _pickTariffVersion(context, settings),
                ),
              ]),

              // ── Appearance
              SectionHeader(context.tr('settings.appearance')),
              SegmentedTabs<ThemeMode>(
                values: const [ThemeMode.dark, ThemeMode.light, ThemeMode.system],
                selected: settings.themeMode,
                label: (m) => switch (m) {
                  ThemeMode.dark => 'Dark',
                  ThemeMode.light => 'Light',
                  ThemeMode.system => 'System',
                },
                onChanged: (m) => settings.themeMode = m,
              ),

              // ── Electricity cost
              SettingsGroup(
                title: context.tr('settings.cost'),
                footer: 'Used by the Cost tab and the bracket warnings.',
                children: [
                  SettingsTile(
                    icon: Icons.price_change_outlined,
                    title: context.tr('settings.tariff'),
                    subtitle: settings.tariffIsDefault ? settings.tariff.source : 'Custom tariff',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TariffScreen())),
                  ),
                  SettingsTile(
                    icon: Icons.home_outlined,
                    title: context.tr('settings.householdUse'),
                    value: '${settings.householdKwhPerMonth.toStringAsFixed(0)} kWh/mo',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TariffScreen())),
                  ),
                ],
              ),

              // ── System
              SettingsGroup(title: context.tr('settings.system'), children: [
                SettingsTile(
                  icon: Icons.monitor_heart_outlined,
                  title: context.trs('Diagnostics'),
                  subtitle: context.trs('Subsystem health, faults and event log'),
                  onTap: () => ShellScope.of(context).value = AppTab.charger,
                ),
                SettingsTile(
                  icon: Icons.vibration_rounded,
                  title: context.trs('Haptic feedback'),
                  trailing: Switch(value: settings.haptics, onChanged: (v) => settings.haptics = v),
                ),
                SettingsTile(
                  key: const Key('settings-reduce-effects'),
                  icon: Icons.motion_photos_off_outlined,
                  title: context.trs('Reduce effects'),
                  subtitle: context.trs('Static Digital Twin scene with values (the system reduce-motion setting also applies)'),
                  trailing: Switch(value: settings.reduceEffects, onChanged: (v) => settings.reduceEffects = v),
                ),
                SettingsTile(
                  key: const Key('settings-demo-tour'),
                  icon: Icons.tour_rounded,
                  title: context.trs('Demo tour'),
                  subtitle: context.trs('Guided walkthrough for presentations (Arabic / English, works offline)'),
                  onTap: () => openDemoTour(context),
                ),
                SettingsTile(
                  key: const Key('settings-edge-ai'),
                  icon: Icons.insights_rounded,
                  title: context.tr('settings.edgeAi'),
                  subtitle: context.trs('Anomaly detection (advisory), monthly forecast, dataset credits'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => EdgeAiScreen(
                      feed: context.anomalyFeed,
                      simulation: settings.connectionMode == ConnectionMode.simulator,
                      forecast: context.services.monthlyForecast,
                    ),
                  )),
                ),
                SettingsTile(
                  icon: Icons.info_outline_rounded,
                  title: 'About ${Brand.displayName}',
                  value: Brand.appVersion,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AboutScreen())),
                ),
                SettingsTile(
                  icon: Icons.school_outlined,
                  title: context.trs('Project information'),
                  subtitle: context.trs('Architecture, hardware and measurement system'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AboutScreen(projectInfo: true))),
                ),
              ]),
            ],
          );
        },
      ),
    );
  }

  Future<void> _report(BuildContext context, CommandResult r, String okText) async {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(r.ok ? okText : rejectionMessage(r.rejection!))));
  }

  Future<void> _rename(BuildContext context, WallboxController c) async {
    final ctrl = TextEditingController(text: c.status.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.trs('Wallbox name')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 24,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Garage Wallbox'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(context.trs('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: Text(context.trs('Save'))),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final r = await c.updateConfig(WallboxConfig(name: name.trim()));
    if (context.mounted) await _report(context, r, 'Wallbox renamed.');
  }

  Future<void> _pickCt(BuildContext context, WallboxController c) async {
    final picked = await showModalBottomSheet<CtModel>(
      context: context,
      builder: (ctx) {
        final p = ctx.palette;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.xl),
            children: [
              Text(context.trs('Current transformer'), style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: Space.xs),
              Text(
                'Voltage-output SCT-013 variants only (internal burden, 1 V RMS at rated current; no external '
                'burden resistor). Fitted: SCT-013-100 "100A/1V". The ESP32 uses the nominal scale until a '
                'reference calibration is stored.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: Space.lg),
              for (final m in CtModel.values)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(m.wire, style: Theme.of(ctx).textTheme.titleSmall),
                  subtitle: Text(m.description, style: Theme.of(ctx).textTheme.bodySmall),
                  trailing: c.status.ctModel == m ? Icon(Icons.check_rounded, color: p.accent) : null,
                  onTap: () => Navigator.pop(ctx, m),
                ),
            ],
          ),
        );
      },
    );
    if (picked == null) return;
    final r = await c.updateConfig(WallboxConfig(ctModelWire: picked.wire));
    if (context.mounted) await _report(context, r, 'Current transformer set to ${picked.wire}.');
  }
}

class _CurrentLimitTile extends StatefulWidget {
  const _CurrentLimitTile({required this.controller});
  final WallboxController controller;

  @override
  State<_CurrentLimitTile> createState() => _CurrentLimitTileState();
}

class _CurrentLimitTileState extends State<_CurrentLimitTile> {
  double? _draft;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = widget.controller;
    final current = c.status.currentLimitA ?? HardwareSpec.defaultCurrentLimitA;
    final v = _draft ?? current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed_rounded, size: 22, color: p.textSecondary),
              const SizedBox(width: Space.lg),
              Expanded(child: Text(context.trs('Maximum allowed current'), style: Theme.of(context).textTheme.titleSmall)),
              ValueUnit(value: v.toStringAsFixed(0), unit: 'A', style: AppType.valueSmall(p)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Slider(
              value: v.clamp(HardwareSpec.minCurrentLimitA, HardwareSpec.maxCurrentLimitA),
              min: HardwareSpec.minCurrentLimitA,
              max: HardwareSpec.maxCurrentLimitA,
              divisions: (HardwareSpec.maxCurrentLimitA - HardwareSpec.minCurrentLimitA).round(),
              label: '${v.toStringAsFixed(0)} A · ≈ ${(v * HardwareSpec.nominalVoltage / 1000).toStringAsFixed(1)} kW',
              semanticFormatterCallback: (x) => '${x.toStringAsFixed(0)} amperes',
              onChanged: c.isLive ? (x) => setState(() => _draft = x) : null,
              onChangeEnd: (x) async {
                final messenger = ScaffoldMessenger.of(context);
                final r = await c.updateConfig(WallboxConfig(currentLimitA: x));
                if (!mounted) return;
                setState(() => _draft = null);
                if (!r.ok) messenger.showSnackBar(SnackBar(content: Text(rejectionMessage(r.rejection!))));
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 38, bottom: Space.sm),
            child: Text(
              'Protective devices rated ${HardwareSpec.protectiveDeviceRatingA.toInt()} A · '
              '≈ ${(v * HardwareSpec.nominalVoltage / 1000).toStringAsFixed(1)} kW at ${HardwareSpec.nominalVoltage.toInt()} V',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _AutoStopTile extends StatelessWidget {
  const _AutoStopTile({required this.controller, required this.settings});
  final WallboxController controller;
  final AppSettings settings;

  static const _options = [0, 5, 10, 20, 30];

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.flag_outlined, size: 22, color: p.textSecondary),
              const SizedBox(width: Space.lg),
              Expanded(child: Text(context.trs('Auto-stop at energy'), style: Theme.of(context).textTheme.titleSmall)),
            ],
          ),
          const SizedBox(height: Space.md),
          Padding(
            padding: const EdgeInsets.only(left: 38),
            child: SegmentedTabs<int>(
              values: _options,
              selected: _options.contains(settings.autoStopKwh) ? settings.autoStopKwh : 0,
              label: (v) => v == 0 ? context.trs('Off') : '$v kWh',
              onChanged: (v) async {
                final r = await controller.updateConfig(WallboxConfig(autoStopEnergyWh: v * 1000.0));
                if (r.ok) {
                  settings.autoStopKwh = v;
                } else if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rejectionMessage(r.rejection!))));
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Undervoltage policy (Run 6, user-confirmed): pause below 195 V for 10 s,
/// resume at >= 200 V for 30 s. Editable; validated here and again by the
/// firmware (stop threshold must stay above the 190 V VA-Protector trip).
class _UndervoltageTile extends StatelessWidget {
  const _UndervoltageTile({required this.controller});
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final uv = controller.status.undervoltage;
    final shown = uv ?? const UndervoltageInfo();
    // Own Material: the tile sits in a coloured card, ink must paint above it.
    return Material(type: MaterialType.transparency, child: ListTile(
      leading: const Icon(Icons.electric_bolt_outlined),
      title: Text(context.trs('Undervoltage protection')),
      subtitle: Text('${shown.summary}\n'
          '${uv == null ? 'Default policy (this firmware does not report it)' : 'Now: ${shown.phase}'} · '
          'VA-Protector trips at ${UvConfig.protectorTripV.toStringAsFixed(0)} V'),
      isThreeLine: true,
      trailing: const Icon(Icons.edit_outlined),
      onTap: () => _edit(context, shown),
    ));
  }

  Future<void> _edit(BuildContext context, UndervoltageInfo cur) async {
    final stopV = TextEditingController(text: cur.stopBelowV.toStringAsFixed(0));
    final stopS = TextEditingController(text: '${cur.stopAfterS}');
    final resV = TextEditingController(text: cur.resumeAtV.toStringAsFixed(0));
    final resS = TextEditingController(text: '${cur.resumeAfterS}');
    String? error;
    final cfg = await showDialog<UvConfig>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          Widget field(TextEditingController c, String label) => TextField(
                controller: c,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: label),
              );
          return AlertDialog(
            title: Text(context.trs('Undervoltage protection')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              field(stopV, 'Pause below (V)'),
              field(stopS, 'for (s)'),
              field(resV, 'Resume at or above (V)'),
              field(resS, 'for (s)'),
              if (error != null) Padding(padding: const EdgeInsets.only(top: Space.md), child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error))),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  final c = UvConfig(
                    stopBelowV: double.tryParse(stopV.text) ?? double.nan,
                    stopAfter: Duration(seconds: int.tryParse(stopS.text) ?? 0),
                    resumeAtV: double.tryParse(resV.text) ?? double.nan,
                    resumeAfter: Duration(seconds: int.tryParse(resS.text) ?? 0),
                  );
                  final why = c.validate();
                  if (why != null) {
                    setState(() => error = why);
                  } else {
                    Navigator.pop(ctx, c);
                  }
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
    if (cfg == null) return;
    final r = await controller.updateConfig(WallboxConfig(
      undervoltageStopV: cfg.stopBelowV,
      undervoltageStopS: cfg.stopAfter.inSeconds,
      undervoltageResumeV: cfg.resumeAtV,
      undervoltageResumeS: cfg.resumeAfter.inSeconds,
    ));
    if (!r.ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rejectionMessage(r.rejection!))));
    }
  }
}

/// Number entry dialog; an empty field clears the value (null).
Future<void> _editNumber(BuildContext context, String title, String unit, double? current, double min, double max,
    void Function(double? v) save) async {
  final ctrl = TextEditingController(text: current?.toString() ?? '');
  final result = await showDialog<(bool, double?)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(suffixText: unit, helperText: 'Between ${min.toStringAsFixed(0)} and ${max.toStringAsFixed(0)}. Empty = not set.'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(context.trs('Cancel'))),
        FilledButton(
          onPressed: () {
            final t = ctrl.text.trim().replaceAll(',', '.');
            if (t.isEmpty) return Navigator.pop(ctx, (true, null));
            final v = double.tryParse(t);
            if (v != null && v >= min && v <= max) Navigator.pop(ctx, (true, v));
          },
          child: Text(context.trs('Save')),
        ),
      ],
    ),
  );
  if (result != null && result.$1) save(result.$2);
}

Future<void> _pickTariffVersion(BuildContext context, AppSettings settings) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(context.tr('settings.tariffVersion.auto')), onTap: () => Navigator.pop(ctx, 'auto')),
        for (final v in TariffBook.all)
          ListTile(
            title: Text(v.id),
            subtitle: Text('${v.verification.label} · ${v.source}'),
            isThreeLine: true,
            onTap: () => Navigator.pop(ctx, v.id),
          ),
      ]),
    ),
  );
  if (picked == null) return;
  settings.tariffVersionOverride = picked == 'auto' ? null : TariffBook.byId(picked);
}
