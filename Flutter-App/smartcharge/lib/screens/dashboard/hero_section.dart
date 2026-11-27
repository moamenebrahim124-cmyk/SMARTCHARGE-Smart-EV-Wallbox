import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/charging_insights.dart';
import '../../state/mission_control.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/status_presentation.dart';
import '../../twin/scene_models.dart';
import '../../widgets/twin/component_sheet.dart';
import '../../widgets/twin/energy_scene.dart';
import '../shell/app_shell.dart';

/// Charging hero: top-down car with charge indicator, delivered energy,
/// session time / time to target and three metric cards.
///
/// Every number is either measured by the wallbox (tagged with its
/// provenance) or an ESTIMATE from measured energy plus values the user
/// entered. Battery % is never shown without a start % from the user — the
/// wallbox has no link to the vehicle.
class HeroSection extends StatefulWidget {
  const HeroSection({super.key, required this.controller, required this.state});

  final WallboxController controller;
  final DisplayState state;

  @override
  State<HeroSection> createState() => _HeroSectionState();
}

class _HeroSectionState extends State<HeroSection> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Session time advances every second between telemetry frames.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.controller.activeSession.value != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final settings = context.settings;
    final cost = context.cost;
    final mc = context.missionControl;
    return ListenableBuilder(
      listenable: Listenable.merge([c.measurements, c.activeSession, settings, cost, mc]),
      builder: (context, _) {
        final p = context.palette;
        final visual = visualOf(widget.state);
        final prov = provenanceOf(c, settings.connectionMode);
        final online = prov != DataProvenance.offline && widget.state != DisplayState.connecting;
        final m = c.measurements.value;
        final session = c.activeSession.value;
        final sessionWh = session?.energyWh;
        final powerW = online && widget.state == DisplayState.charging ? m?.power : null;
        final mission = mc.focusMission;
        final activeMission = mission != null && mission.status == 'ACTIVE' ? mission : null;
        final est = estimateCharging(
          sessionWh: sessionWh,
          powerW: powerW,
          startSocPct: session == null ? null : settings.sessionStartSoc(session.sessionId),
          capacityKwh: settings.vehicleCapacityKwh,
          efficiencyPct: settings.chargingEfficiencyPct,
          kmPerKwh: settings.vehicleKmPerKwh,
          missionTargetWh: activeMission?.targetWh,
          missionDeliveredWh: activeMission?.deliveredWh,
          autoStopWh: c.status.autoStopWh,
        );

        return Column(
          children: [
            EnergyScene(
              model: liveSceneModel(c, settings.connectionMode, socPct: est.socPct),
              onTap: (comp) => _inspect(context, comp, est),
            ),
            if (est.progress != null)
              Padding(
                padding: const EdgeInsets.only(top: Space.sm),
                child: Text(
                  '${(est.progress! * 100).toStringAsFixed(0)} % of the ${est.targetSource == TargetSource.mission ? 'mission' : 'auto-stop'} target',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textPrimary),
                ),
              ),
            if (session != null && est.socPct == null)
              TextButton.icon(
                onPressed: () => _editBattery(context, session.sessionId),
                icon: const Icon(Icons.battery_unknown_rounded, size: 18),
                label: Text(context.trs('Battery % unavailable — enter it')),
              )
            else if (session != null)
              TextButton(
                onPressed: () => _editBattery(context, session.sessionId),
                child: Text(
                  est.socAssumesDefaultEfficiency ? 'Estimated from your start % · assumes 90 % efficiency' : 'Estimated from your start %',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            const SizedBox(height: Space.xs),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(visual.icon, size: 18, color: visual.tone.color(p)),
                const SizedBox(width: 6),
                Text(
                  _title(context.trs(visual.label)),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(color: p.textPrimary, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: Space.sm),
                DataBadge.provenance(prov, p),
              ],
            ),
            const SizedBox(height: Space.sm),
            Semantics(
              label: 'Energy delivered this session ${sessionWh == null ? 'unavailable' : Fmt.kwh(sessionWh, digits: 2)}',
              excludeSemantics: true,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  AnimatedNumber(
                    value: sessionWh == null ? null : sessionWh / 1000,
                    format: (v) => v.toStringAsFixed(2),
                    style: AppType.heroValue(p).copyWith(fontSize: 34, color: online ? p.textPrimary : p.textTertiary),
                  ),
                  const SizedBox(width: 5),
                  Text('kWh', style: AppType.unit(p).copyWith(fontSize: 15)),
                ],
              ),
            ),
            Text(sessionWh == null ? context.trs('No active session') : 'Delivered this session', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: Space.md),
            _TimeLine(session: session, est: est, state: widget.state, caption: context.trs(visual.caption)),
            const SizedBox(height: Space.lg),
            _MetricRow(est: est, session: session, sessionCost: online ? cost.snapshot.sessionCostEgp : null, prov: prov),
            if (mission != null) ...[
              const SizedBox(height: Space.md),
              _MissionStrip(mission: mission),
            ],
          ],
        );
      },
    );
  }

  void _inspect(BuildContext context, SceneComponent comp, ChargingEstimates est) {
    final c = widget.controller;
    final st = c.status;
    final m = c.measurements.value;
    final prov = provenanceOf(c, context.settings.connectionMode);
    final q = c.isLive ? (prov == DataProvenance.unverified ? context.trs('UNCALIBRATED') : prov.label) : (c.link.phase == LinkPhase.stale ? 'STALE' : 'OFFLINE');
    String v(double? x, String unit, int d) => x == null ? '—' : '${x.toStringAsFixed(d)} $unit';
    switch (comp) {
      case SceneComponent.grid:
        showComponentSheet(context, icon: Icons.electrical_services_rounded, title: context.trs('Grid supply'), subtitle: context.trs('Reported by the ESP32'), rows: [
          DetailRow(context.trs('Grid'), !c.isLive ? '—' : (!st.gridMeasured ? st.gridLabel : (st.gridAvailable ? context.trs('Available') : context.trs('No AC'))),
              quality: !c.isLive ? q : (st.gridMeasured ? 'LIVE' : 'UNAVAILABLE')),
          DetailRow('Voltage', v(m?.voltage, 'V', 1), quality: m?.voltage == null ? 'UNAVAILABLE' : q),
          DetailRow('Frequency', v(m?.frequency, 'Hz', 2), quality: m?.frequency == null ? 'UNAVAILABLE' : q),
          DetailRow(context.trs('Electronics backup'), !c.isLive ? '—' : (st.backupActive ? context.trs('Active') : context.trs('Off')), quality: c.isLive ? 'LIVE' : q),
          DetailRow(
            'Load management',
            st.loadManagementNote == null
                ? 'Not reported'
                : (st.loadManagementNote!.startsWith('DISABLED') ? context.tr('lm.disabledReal') : st.loadManagementNote!),
            quality: st.loadManagementNote == null ? 'UNAVAILABLE' : (st.loadManagementNote!.startsWith('DISABLED') ? 'DISABLED' : 'LIVE'),
          ),
        ]);
      case SceneComponent.wallbox:
        showComponentSheet(context, icon: Icons.ev_station_rounded, title: st.name, subtitle: '${st.deviceId} · firmware ${st.firmwareVersion}', rows: [
          DetailRow('State', c.isLive ? c.chargingStatus.wire : '—', quality: c.isLive ? 'LIVE' : q),
          DetailRow('Contactor (commanded)', c.isLive ? st.contactorState.wire : '—', quality: c.isLive ? 'LIVE' : q),
          DetailRow('RFID', c.isLive ? st.rfidState.wire : '—', quality: c.isLive ? 'LIVE' : q),
          DetailRow('Current limit', v(st.currentLimitA, 'A', 0), quality: st.currentLimitA == null ? 'UNAVAILABLE' : 'LIVE'),
          DetailRow('Meter source', st.measurementSource ?? 'Not reported', quality: st.measurementSource == null ? 'UNAVAILABLE' : (st.measurementSource == 'SIMULATED' ? context.trs('SIMULATED') : 'REAL')),
          DetailRow('Current calibration', st.currentCalibrated == null ? 'Not reported' : (st.currentCalibrated! ? 'Reference' : 'Nominal'),
              quality: st.currentCalibrated == false ? context.trs('UNCALIBRATED') : (st.currentCalibrated == null ? 'UNAVAILABLE' : 'REAL')),
          DetailRow('Coil relay (GPIO12)', relayModeLabel(st.relayMode), quality: st.relayMode == null ? 'UNAVAILABLE' : 'REPORTED'),
          DetailRow('Coil output', st.relayOutputOn == null ? 'Not reported' : (st.relayOutputOn! ? 'ON' : 'OFF (${st.relayBlock ?? '—'})'),
              quality: st.relayOutputOn == null ? 'UNAVAILABLE' : 'REPORTED'),
        ], footnote: 'The contactor state is the commanded state; the coil output is the ESP32 pin level. There is no auxiliary contact to confirm the contactor physically.');
      case SceneComponent.cable:
        showComponentSheet(context, icon: Icons.bolt_rounded, title: context.trs('Energy flow'), subtitle: context.trs('Measured by the wallbox'), rows: [
          DetailRow('Active power', m?.power == null ? '—' : Fmt.kw(m!.power!), quality: m?.power == null ? 'UNAVAILABLE' : q),
          DetailRow('Current', v(m?.current, 'A', 2), quality: m?.current == null ? 'UNAVAILABLE' : q),
          DetailRow('Power factor', v(m?.powerFactor, '', 3), quality: m?.powerFactor == null ? 'UNAVAILABLE' : q),
          DetailRow('Session energy', c.activeSession.value == null || !c.activeSession.value!.energyMeasured ? '—' : Fmt.kwh(c.activeSession.value!.energyWh, digits: 2),
              quality: c.activeSession.value == null ? 'UNAVAILABLE' : q),
        ], footnote: 'Particles move only when the wallbox reports CHARGING, a closed contactor and measurable power.');
      case SceneComponent.vehicle:
        showComponentSheet(context, icon: Icons.directions_car_filled_rounded, title: context.trs('Vehicle'), subtitle: context.trs('No data link: the wallbox cannot read the car'), rows: [
          DetailRow('Battery', est.socPct == null ? 'Unknown' : '${est.socPct!.toStringAsFixed(0)} %', quality: est.socPct == null ? 'UNAVAILABLE' : 'ESTIMATED'),
          DetailRow('Capacity', v(context.settings.vehicleCapacityKwh, 'kWh', 1), quality: context.settings.vehicleCapacityKwh == null ? 'UNAVAILABLE' : 'YOUR INPUT'),
          DetailRow('Range added', est.rangeAddedKm == null ? '—' : '${est.rangeAddedKm!.toStringAsFixed(0)} km', quality: est.rangeAddedKm == null ? 'UNAVAILABLE' : 'ESTIMATED'),
          DetailRow('Time to target', est.remaining == null ? '—' : Fmt.clock(est.remaining!), quality: est.remaining == null ? 'UNAVAILABLE' : 'ESTIMATED'),
        ]);
    }
  }

  static String _title(String upper) => upper.isEmpty ? upper : upper[0] + upper.substring(1).toLowerCase();

  Future<void> _editBattery(BuildContext context, String sessionId) async {
    final s = context.settings;
    final socCtrl = TextEditingController(text: s.sessionStartSoc(sessionId)?.toStringAsFixed(0) ?? '');
    final capCtrl = TextEditingController(text: s.vehicleCapacityKwh?.toStringAsFixed(1) ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.trs('Battery level')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This wallbox cannot read your car. Enter the battery % shown in the car when this session '
                'started; the app then estimates the level from the measured energy.'),
            const SizedBox(height: Space.md),
            TextField(
              controller: socCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: context.trs('Battery % at session start'), suffixText: '%'),
            ),
            TextField(
              controller: capCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Usable battery capacity', suffixText: 'kWh'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.trs('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(context.trs('Save'))),
        ],
      ),
    );
    if (saved != true) return;
    final soc = double.tryParse(socCtrl.text.replaceAll(',', '.'));
    final cap = double.tryParse(capCtrl.text.replaceAll(',', '.'));
    if (soc != null && soc >= 0 && soc <= 100) s.setSessionStartSoc(sessionId, soc);
    if (cap != null && cap >= 1 && cap <= 250) s.vehicleCapacityKwh = cap;
  }
}

class _TimeLine extends StatelessWidget {
  const _TimeLine({required this.session, required this.est, required this.state, required this.caption});

  final ChargingSession? session;
  final ChargingEstimates est;
  final DisplayState state;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    if (est.remaining != null) {
      final src = est.targetSource == TargetSource.mission ? 'mission target' : 'auto-stop target';
      return Column(
        children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(Fmt.clock(est.remaining!), style: AppType.valueMedium(p)),
            const SizedBox(width: Space.sm),
            DataBadge.estimate(p),
          ]),
          Text('Time remaining to the $src at the current power', style: t.bodySmall, textAlign: TextAlign.center),
        ],
      );
    }
    final hint = session == null
        ? caption
        : est.targetSource == null
            ? 'Set a mission or an auto-stop target to estimate time remaining'
            : (state == DisplayState.charging ? 'Waiting for a power reading to estimate time remaining' : caption);
    return Text(hint, style: t.bodySmall, textAlign: TextAlign.center);
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.est, required this.session, required this.sessionCost, required this.prov});

  final ChargingEstimates est;
  final ChargingSession? session;
  final double? sessionCost;
  final DataProvenance prov;

  @override
  Widget build(BuildContext context) {
    final settings = context.settings;
    final s = session;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _Metric(
              label: context.trs('Range added'),
              value: est.rangeAddedKm == null ? null : '${est.rangeAddedKm!.toStringAsFixed(0)} km',
              tag: '≈',
              empty: s == null ? context.trs('No session') : (settings.vehicleKmPerKwh == null ? 'Set km/kWh' : '—'),
              onEmptyTap: s != null && settings.vehicleKmPerKwh == null ? () => _setEfficiency(context) : null,
            ),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: _Metric(
              label: context.trs('Duration'),
              value: s == null ? null : Fmt.clock(s.duration()),
              tag: prov == DataProvenance.simulated ? 'SIM.' : null,
              empty: context.trs('No session'),
            ),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: _Metric(
              label: context.trs('Session cost'),
              value: sessionCost == null || s == null ? null : '${sessionCost!.toStringAsFixed(2)} EGP',
              tag: '≈',
              empty: s == null ? context.trs('No session') : '—',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _setEfficiency(BuildContext context) async {
    final ctrl = TextEditingController();
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.trs('Vehicle efficiency')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Driving efficiency', suffixText: 'km/kWh', helperText: context.trs('From your car’s trip computer')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(context.trs('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctrl.text.replaceAll(',', '.'))), child: Text(context.trs('Save'))),
        ],
      ),
    );
    if (v != null && v >= 1 && v <= 15 && context.mounted) context.settings.vehicleKmPerKwh = v;
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, required this.empty, this.tag, this.onEmptyTap});

  final String label;
  final String? value;
  final String empty;
  final String? tag;
  final VoidCallback? onEmptyTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.md),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value ?? empty,
              style: value == null
                  ? Theme.of(context).textTheme.bodySmall?.copyWith(color: onEmptyTap != null ? p.accent : p.textTertiary)
                  : AppType.valueSmall(p).copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(child: Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11), overflow: TextOverflow.ellipsis)),
              if (tag != null && value != null) ...[
                const SizedBox(width: 4),
                Text(tag!, style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w800, color: p.accent, letterSpacing: 0.6)),
              ],
            ],
          ),
        ],
      ),
    );
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: p.border)),
      clipBehavior: Clip.antiAlias,
      child: value == null && onEmptyTap != null ? InkWell(onTap: onEmptyTap, child: content) : content,
    );
  }
}

class _MissionStrip extends StatelessWidget {
  const _MissionStrip({required this.mission});
  final McMission mission;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final target = mission.targetWh;
    final done = mission.deliveredWh;
    final frac = target != null && done != null && target > 0 ? (done / target).clamp(0.0, 1.0) : null;
    final tone = switch (mission.status) {
      'ACTIVE' => mission.atRisk ? p.warning : p.positive,
      'NEEDS_INTERVENTION' => p.critical,
      _ => p.accent,
    };
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: tone.withValues(alpha: 0.5))),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => ShellScope.of(context).value = AppTab.twin,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.auto_awesome_rounded, size: 16, color: tone),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('Mission · ${mission.status.replaceAll('_', ' ')}',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(color: p.textPrimary)),
                ),
                Icon(Icons.chevron_right_rounded, color: p.textTertiary),
              ]),
              if (frac != null) ...[
                const SizedBox(height: Space.sm),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(value: frac, minHeight: 5, color: tone, backgroundColor: p.surfaceSunken),
                ),
                const SizedBox(height: 4),
                Text(
                  '${Fmt.kwh(done!, digits: 2)} of ${Fmt.kwh(target!, digits: 1)}'
                  '${mission.deadline != null ? ' · by ${Fmt.time(mission.deadline!)}' : ''}'
                  '${mission.dataProvenance == 'SIMULATED' ? ' · SIMULATED meter' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ] else if (mission.statusReason != null) ...[
                const SizedBox(height: 4),
                Text(mission.statusReason!, style: Theme.of(context).textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
