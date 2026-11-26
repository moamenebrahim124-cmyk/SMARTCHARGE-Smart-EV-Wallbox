import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../comparison/comparison_view.dart';
import '../../comparison/twin_sim_comparison.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../domain/load_manager.dart';
import '../../models/models.dart';
import '../../simulator/sim_config.dart';
import '../../simulator/sim_event.dart';
import '../../simulator/virtual_wallbox.dart';
import '../../simulator/virtual_wallbox_service.dart';
import '../../widgets/common/segmented_tabs.dart';
import '../../widgets/common/surfaces.dart';
import 'simulation_banner.dart';

/// Virtual wallbox control room. Talks ONLY to [VirtualWallboxControl]; it has
/// no import path to the ESP32 / cloud services (test/sim_isolation_test.dart).
/// Every number shown comes from the simulator snapshot or the comparison
/// layer — nothing is calculated here.
class SimulatorScreen extends StatelessWidget {
  const SimulatorScreen({super.key, required this.control, this.physicalRelayState, this.onOpenAssistant, this.onOpenEdgeAi, this.onOpenDemo, this.onOpenTour});

  final VirtualWallboxControl control;

  /// Opens the AI charging assistant (injected by the caller, so this screen
  /// keeps no import path to it).
  final VoidCallback? onOpenAssistant;

  /// Opens the Edge-AI anomaly view (injected, like the assistant).
  final VoidCallback? onOpenEdgeAi;

  /// Opens the one-tap Demo Scenario (Run 5), injected by the panel.
  final VoidCallback? onOpenDemo;

  /// Guided demo tour (Demo Mode).
  final VoidCallback? onOpenTour;

  /// Contactor state from REAL telemetry when a physical wallbox is online;
  /// null → "unknown — not controlled by Simulator".
  final String? Function()? physicalRelayState;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          const SimulationModeBanner(),
          Expanded(
            child: AnimatedBuilder(
              animation: control,
              builder: (context, _) => _Body(control: control, physical: physicalRelayState?.call(), onOpenAssistant: onOpenAssistant, onOpenEdgeAi: onOpenEdgeAi, onOpenDemo: onOpenDemo, onOpenTour: onOpenTour),
            ),
          ),
        ],
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.control, required this.physical, this.onOpenAssistant, this.onOpenEdgeAi, this.onOpenDemo, this.onOpenTour});
  final VirtualWallboxControl control;
  final String? physical;
  final VoidCallback? onOpenAssistant;
  final VoidCallback? onOpenEdgeAi;
  final VoidCallback? onOpenDemo;
  final VoidCallback? onOpenTour;

  static String _hhmmss(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
  static String _dur(Duration? d) {
    if (d == null) return '—';
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  static String _n(double? v, int d) => v == null ? '—' : v.toStringAsFixed(d);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = control.snapshot;
    final sum = control.summary();
    final cmp = sum == null ? null : compareTwinAndSim(sum);
    final text = Theme.of(context).textTheme;
    final labelColor = switch (s.label) {
      DataLabel.simulated => SimulationModeBanner.color,
      DataLabel.stale => p.warning,
      _ => p.neutral,
    };

    Widget tag(String t, Color c) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: c.withValues(alpha: 0.5), width: 0.8),
          ),
          child: Text(t, style: TextStyle(color: c, fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
        );

    Widget section(String title, {Widget? trailing}) => SectionHeader(title, trailing: trailing);

    Widget btn(String label, IconData icon, VoidCallback? onTap, {Color? color, Key? key}) => OutlinedButton.icon(
          key: key,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 42),
            foregroundColor: color ?? p.textPrimary,
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
          ),
          onPressed: onTap,
          icon: Icon(icon, size: 17),
          label: Text(label, style: const TextStyle(fontSize: 12.5), overflow: TextOverflow.ellipsis),
        );

    Widget wrap(List<Widget> children) => Wrap(spacing: Space.sm, runSpacing: Space.sm, children: children);

    Widget metric(String label, String value, String unit) => SizedBox(
          width: 104,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.trs(label).toUpperCase(), style: AppType.overline(p).copyWith(fontSize: 9)),
            const SizedBox(height: 2),
            ValueUnit(value: value, unit: unit, style: AppType.valueSmall(p)),
          ]),
        );

    void cmd(WallboxCommand c) async {
      final r = await control.command(c);
      if (!context.mounted || r.ok) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('[SIM] ${c.wire} rejected: ${r.rejection!.wire}'), duration: const Duration(seconds: 2)));
    }

    final m = s.measurements;
    final settingIsPreset = s.chargerSettingA == 16 || s.chargerSettingA == 20;
    final events = control.simEvents.reversed.take(40).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.huge),
      children: [
        Row(children: [
          IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back_rounded)),
          Expanded(child: Text(context.trs('Virtual wallbox'), style: text.titleLarge)),
          if (onOpenAssistant != null)
            IconButton(
              key: const Key('sim-open-assistant'),
              tooltip: context.trs('AI charging assistant'),
              onPressed: onOpenAssistant,
              icon: const Icon(Icons.forum_outlined),
            ),
          if (onOpenEdgeAi != null)
            IconButton(
              key: const Key('sim-open-edge-ai'),
              tooltip: context.trs('Edge AI anomaly detection'),
              onPressed: onOpenEdgeAi,
              icon: const Icon(Icons.insights_rounded),
            ),
          if (onOpenTour != null)
            IconButton(
              key: const Key('sim-open-tour'),
              tooltip: context.trs('Demo tour'),
              onPressed: onOpenTour,
              icon: const Icon(Icons.tour_rounded),
            ),
          if (onOpenDemo != null)
            IconButton(
              key: const Key('sim-open-demo'),
              tooltip: context.trs('Demo scenario'),
              onPressed: onOpenDemo,
              icon: const Icon(Icons.slideshow_rounded),
            ),
          TextButton.icon(
            key: const Key('sim-reset'),
            onPressed: control.reset,
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: Text(context.trs('Reset')),
          ),
        ]),

        // ── Status ──
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(s.state.wire, key: const Key('sim-state'), style: AppType.valueMedium(p))),
              tag(s.label.wire, labelColor),
              const SizedBox(width: 6),
              tag('SIM', SimulationModeBanner.color),
            ]),
            const SizedBox(height: Space.xs),
            Text('Sim time ${_hhmmss(s.simTime)} · +${_dur(s.t)} since start', style: text.bodySmall),
            if (control.preset != null) Text('Preset: ${control.preset!.label}', style: text.bodySmall),
            const SizedBox(height: Space.md),
            Text(context.trs('TIME ACCELERATION'), style: AppType.overline(p)),
            const SizedBox(height: Space.xs),
            SegmentedTabs<int>(
              values: VirtualWallbox.speeds,
              selected: s.speed,
              label: (v) => '$v×',
              onChanged: control.setSpeed,
            ),
          ]),
        ),

        // ── Relay / contactor ──
        section(context.trs('RELAY / CONTACTOR')),
        AppCard(
          child: Column(children: [
            _kv(context, context.trs('Requested (virtual)'), s.requestedOn == null ? context.trs('nothing requested') : (s.requestedOn! ? 'ON' : context.trs('OFF'))),
            _kv(context, context.trs('Simulated contactor'), s.contactorClosed ? 'CLOSED' : context.trs('OPEN'), key: const Key('sim-contactor')),
            _kv(context, context.trs('Physical state'), physical ?? context.trs('unknown — not controlled by Simulator'), key: const Key('sim-physical')),
          ]),
        ),

        // ── Telemetry ──
        section(context.trs('TELEMETRY'), trailing: tag(s.label.wire, labelColor)),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            wrap([
              metric('Voltage', _n(m.voltage, 1), 'V'),
              metric('EV current', _n(m.current, 2), 'A'),
              metric('House (base)', _n(s.houseA, 1), 'A'),
              metric('House main', _n(s.houseTotalA, 1), 'A'),
              metric('Power', _n(m.power, 0), 'W'),
              metric('Energy', _n(s.sessionEnergyWh == null ? null : s.sessionEnergyWh! / 1000, 3), 'kWh'),
              metric('Duration', _dur(s.sessionDuration), ''),
              metric('Month to date', _n(s.monthToDateKwh, 1), 'kWh'),
              metric('Session cost', _n(s.sessionCostEgp, 2), 'EGP'),
            ]),
            const SizedBox(height: Space.md),
            Text(
              'Load management ${s.lmState.wire}${s.lmReason == null ? '' : ' — ${s.lmReason}'}',
              style: TextStyle(fontSize: 12.5, color: s.lmState == LmState.ok ? p.positive : p.warning, fontWeight: FontWeight.w600),
            ),
            if (s.faults.isNotEmpty)
              Text('Faults: ${s.faults.map((f) => f.wire).join(', ')}', style: TextStyle(fontSize: 12.5, color: p.critical)),
            const SizedBox(height: Space.xs),
            Text('Assumptions: ${control.config.assumptions.describe().join(' ')}', style: text.bodySmall),
          ]),
        ),

        // ── Presets ──
        section(context.trs('PRESETS')),
        wrap([
          for (final pr in SimPreset.values)
            ActionChip(key: Key('preset-${pr.name}'), label: Text(pr.label), onPressed: () => control.applyPreset(pr)),
        ]),

        // ── Session ──
        section('SESSION (VIRTUAL COMMANDS)'),
        wrap([
          btn('Quick start', Icons.play_circle_outline_rounded, () => control.quickStart(), color: p.positive, key: const Key('sim-quick-start')),
          btn('Request card', Icons.contactless_outlined, () => cmd(WallboxCommand.requestAuthorization)),
          btn('Valid card', Icons.credit_card_rounded, () => control.presentVirtualCard(valid: true)),
          btn('Unknown card', Icons.credit_card_off_rounded, () => control.presentVirtualCard(valid: false)),
          btn('Start', Icons.play_arrow_rounded, () => cmd(WallboxCommand.startCharging)),
          btn('Pause', Icons.pause_rounded, () => cmd(WallboxCommand.pauseCharging), key: const Key('sim-pause')),
          btn('Resume', Icons.play_arrow_rounded, () => cmd(WallboxCommand.resumeCharging)),
          btn('Stop', Icons.stop_rounded, () => cmd(WallboxCommand.stopCharging), color: p.critical),
        ]),

        // ── Portable charger ──
        section('PORTABLE CHARGER SETTING'),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.trs('The current is set MANUALLY on the portable charger. The wallbox only switches ON/OFF — this is not a wallbox command.'),
                style: text.bodySmall),
            const SizedBox(height: Space.sm),
            SegmentedTabs<String>(
              values: const ['16 A', '20 A', 'Custom'],
              selected: s.chargerSettingA == 16 ? '16 A' : (s.chargerSettingA == 20 ? '20 A' : 'Custom'),
              label: (v) => v,
              onChanged: (v) => control.setChargerSetting(v == '16 A' ? 16 : (v == '20 A' ? 20 : 13)),
            ),
            if (!settingIsPreset)
              Slider(
                value: s.chargerSettingA,
                min: 6,
                max: 20,
                divisions: 14,
                label: '${s.chargerSettingA.toStringAsFixed(0)} A',
                onChanged: control.setChargerSetting,
              ),
          ]),
        ),

        // ── Grid & voltage ──
        section('SUPPLY'),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Voltage override: ${s.voltageOverride == null ? 'off (≈230 V)' : '${s.voltageOverride!.toStringAsFixed(0)} V'}',
                style: text.bodyMedium),
            Slider(
              value: s.voltageOverride ?? 230,
              min: 180,
              max: 260,
              divisions: 80,
              label: '${(s.voltageOverride ?? 230).toStringAsFixed(0)} V',
              onChanged: control.setVoltageOverride,
            ),
            Text('Firmware: pauses below 195 V for 10 s, resumes at ≥ 200 V for 30 s; overvoltage fault above 253 V '
                '(hardware VA-Protector: 190 V / 250 V).', style: text.bodySmall),
            const SizedBox(height: Space.sm),
            wrap([
              btn('Nominal voltage', Icons.restart_alt_rounded, () => control.setVoltageOverride(null)),
              btn('Grid failure', Icons.power_off_rounded, () => control.cutGrid(), color: p.warning),
              btn('Grid recovery', Icons.power_rounded, () => control.restoreGrid(), color: p.positive),
            ]),
          ]),
        ),

        // ── Sensors ──
        section('SENSORS'),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Noise σ ${s.noisePct.toStringAsFixed(1)} % of reading', style: text.bodyMedium),
            Slider(value: s.noisePct, min: 0, max: 10, divisions: 20, onChanged: (v) => control.setNoise(noisePct: v)),
            Text('Current-sensor drift ${s.driftPctPerHour.toStringAsFixed(1)} %/h', style: text.bodyMedium),
            Slider(
                value: s.driftPctPerHour, min: -5, max: 5, divisions: 20, onChanged: (v) => control.setNoise(driftPctPerHour: v)),
          ]),
        ),

        // ── Communication ──
        section('COMMUNICATION'),
        wrap([
          btn('Lose link 5 min', Icons.wifi_off_rounded, () => control.loseLink(const Duration(minutes: 5)), key: const Key('sim-link-loss')),
          btn('Stale data 3 min', Icons.hourglass_bottom_rounded, () => control.staleTelemetry(const Duration(minutes: 3))),
          btn('Restore', Icons.wifi_rounded, control.restoreLink, color: p.positive),
        ]),

        // ── Load ──
        section('HOUSE LOAD (LIMIT ${control.config.houseLimitA.toStringAsFixed(0)} A)'),
        wrap([
          btn('House +25 A for 15 min', Icons.local_fire_department_outlined, () => control.houseSpike(25, const Duration(minutes: 15)),
              color: p.warning),
          Text('Profile: ${control.config.houseProfile.label}', style: text.bodySmall),
        ]),
        // Run 4: house-load source, UCI (Paris, public data) vs Egypt model (modeled).
        wrap([
          for (final h in const [HouseProfile.uciMedian, HouseProfile.egyptModel])
            ChoiceChip(
              key: Key('sim-house-${h.name}'),
              label: Text(context.tr(h == HouseProfile.uciMedian ? 'sim.house.uci' : 'sim.house.egypt')),
              selected: control.config.houseProfile == h,
              onSelected: (_) => control.setHouseProfile(h),
            ),
        ]),

        // ── Abnormal ──
        section('ABNORMAL TRANSITIONS & FAULTS'),
        wrap([
          for (final a in SimAbnormal.values) btn(a.label, Icons.warning_amber_rounded, () => control.triggerAbnormal(a), color: p.critical),
          btn('RFID reader fault', Icons.contactless_outlined, () => control.injectFault(FaultCode.rfidReader)),
          btn('Clear faults', Icons.healing_rounded, () => control.clearInjectedFaults(), color: p.positive),
        ]),

        // ── Twin comparison ──
        section('DIGITAL TWIN COMPARISON'),
        if (cmp == null)
          Text(context.trs('Start a session to compare the Twin prediction with the simulation.'), style: text.bodySmall)
        else
          TwinSimComparisonCard(comparison: cmp),

        // ── Event log ──
        section('EVENT LOG'),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final e in events)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 64, child: Text(_hhmmss(e.simTime), style: AppType.mono(p).copyWith(fontSize: 11))),
                  Expanded(
                    child: Text(e.message,
                        style: TextStyle(
                          fontSize: 12,
                          color: switch (e.kind) {
                            SimEventKind.faultRaised || SimEventKind.commandRejected => p.critical,
                            SimEventKind.pausedByLoadManager || SimEventKind.linkLost || SimEventKind.telemetryStale => p.warning,
                            _ => p.textPrimary,
                          },
                        )),
                  ),
                ]),
              ),
          ]),
        ),
      ],
    );
  }

  Widget _kv(BuildContext context, String k, String v, {Key? key}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Text(k, style: Theme.of(context).textTheme.bodyMedium)),
          Flexible(
            child: Text(v, key: key, textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          ),
        ]),
      );
}
