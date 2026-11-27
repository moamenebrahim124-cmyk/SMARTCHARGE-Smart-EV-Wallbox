import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/banners/system_banners.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/status_chip/status_chip.dart';
import 'power_architecture.dart';

/// Industrial-style diagnostics: power domains, subsystem health,
/// active faults, measurement chain and the wallbox event log.
class ChargerScreen extends StatelessWidget {
  const ChargerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wallbox;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final live = c.isLive;
          final s = c.status;
          final p = context.palette;
          return ListView(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.lg, Space.gutter, Space.xxxl),
            children: [
              Text(context.trs('Charger'), style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: Space.xs),
              Text(
                live ? '${s.name} · ${s.deviceId} · fw ${s.firmwareVersion}' : 'Wallbox not connected',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: Space.xl),
              _OverallHealth(controller: c),
              const SectionHeader('Power domains'),
              PowerArchitectureCard(status: s, live: live),
              const SectionHeader('Subsystems'),
              _DiagnosticsGrid(controller: c),
              if (c.faults.isNotEmpty) ...[
                const SectionHeader('Active faults'),
                AppCard(
                  borderColor: p.critical.withValues(alpha: 0.4),
                  child: Column(children: [for (final f in c.faults) FaultRow(f)]),
                ),
              ],
              const SectionHeader('Measurement chain'),
              const _MeasurementChain(),
              const SectionHeader('Device'),
              _DeviceInfo(status: s, live: live),
              SectionHeader('Event log', trailing: Text('${c.events.length}', style: AppType.overline(p))),
              _EventLog(events: c.events.take(25).toList()),
            ],
          );
        },
      ),
    );
  }
}

class _OverallHealth extends StatelessWidget {
  const _OverallHealth({required this.controller});
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = controller;
    final (title, body, tone, icon) = !c.isLive
        ? ('No live data', 'Diagnostics resume when the wallbox reconnects.', Tone.neutral, Icons.wifi_off_rounded)
        : !c.status.gridAvailable
            ? (context.trs('No AC'), context.trs('No mains voltage at the wallbox. EV charging unavailable.'), Tone.warning, Icons.power_off_rounded)
            : c.faults.isNotEmpty
                ? ('Attention required', '${c.faults.length} active ${c.faults.length == 1 ? 'fault' : 'faults'} reported by the wallbox.', Tone.critical, Icons.error_outline_rounded)
                : (context.trs('All systems nominal'), context.trs('Every subsystem reports normal operation.'), Tone.positive, Icons.verified_outlined);
    final color = tone.color(p);
    return AppCard(
      borderColor: color.withValues(alpha: 0.35),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(icon, color: color),
          ),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(body, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

typedef _Diag = ({String label, String value, Tone tone, IndicatorShape shape, IconData icon});

class _DiagnosticsGrid extends StatelessWidget {
  const _DiagnosticsGrid({required this.controller});
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.status;
    final live = c.isLive;
    const unknown = (value: '—', tone: Tone.neutral, shape: IndicatorShape.hollow);

    _Diag d(String label, IconData icon, ({String value, Tone tone, IndicatorShape shape}) v) =>
        (label: label, value: v.value, tone: v.tone, shape: v.shape, icon: icon);
    ({String value, Tone tone, IndicatorShape shape}) on(String v) => (value: v, tone: Tone.positive, shape: IndicatorShape.filled);
    ({String value, Tone tone, IndicatorShape shape}) idle(String v) => (value: v, tone: Tone.neutral, shape: IndicatorShape.hollow);
    ({String value, Tone tone, IndicatorShape shape}) warn(String v) => (value: v, tone: Tone.warning, shape: IndicatorShape.triangle);
    ({String value, Tone tone, IndicatorShape shape}) bad(String v) => (value: v, tone: Tone.critical, shape: IndicatorShape.triangle);
    // Per channel (F1/F2): the firmware's detailed state wins when present
    // (NO_AC, NO_LOAD, FLAT_AT_RAIL …); otherwise the v1 summary.
    ({String value, Tone tone, IndicatorShape shape}) sensor(SensorStatus st, SensorChannelInfo? ch) {
      if (ch != null && st != SensorStatus.error) {
        return switch (ch.kind) {
          ReadingKind.valid => on('OK'),
          ReadingKind.noAc => idle('NO AC'),
          ReadingKind.noLoad => on(context.trs('NO LOAD (0 A)')),
          ReadingKind.disconnected => bad('DISCONNECTED?'),
          ReadingKind.invalid => warn('INVALID · ${ch.state.wire}'),
          ReadingKind.offline => unknown,
        };
      }
      return switch (st) {
        SensorStatus.ok => on('OK'),
        SensorStatus.invalid => warn('INVALID'),
        SensorStatus.error => bad(ch == null ? 'ERROR' : 'ERROR · ${ch.state.wire}'),
        SensorStatus.notInstalled => (value: 'NOT INSTALLED', tone: Tone.neutral, shape: IndicatorShape.hollow),
        SensorStatus.unknown => unknown,
      };
    }

    final items = <_Diag>[
      d(context.trs('Grid'), Icons.electrical_services_rounded, !live ? unknown : !s.gridMeasured ? unknown : s.gridAvailable ? on(context.trs('ONLINE')) : warn(context.trs('NO AC'))),
      d('Wallbox', Icons.ev_station_rounded, live ? on(context.trs('ONLINE')) : idle('OFFLINE')),
      d(context.trs('Contactor'), Icons.toggle_on_outlined, !live
          ? unknown
          : switch (s.contactorState) {
              ContactorState.closed => on('ON'),
              ContactorState.open => (value: context.trs('OFF'), tone: Tone.neutral, shape: IndicatorShape.square),
              ContactorState.fault => bad('FAULT'),
            }),
      d('Charging', Icons.bolt_rounded, !live
          ? unknown
          : c.chargingStatus == ChargingStatus.charging
              ? on('ACTIVE')
              : (value: context.trs('STOPPED'), tone: Tone.neutral, shape: IndicatorShape.square)),
      d('RFID', Icons.contactless_rounded, !live
          ? unknown
          : switch (s.rfidState) {
              RfidState.ready => (value: context.trs('READY'), tone: Tone.accent, shape: IndicatorShape.filled),
              RfidState.authenticated => on('AUTHENTICATED'),
              RfidState.denied => warn('DENIED'),
              RfidState.error => bad('ERROR'),
            }),
      d(context.trs('Electronics backup'), Icons.battery_charging_full_rounded, !live ? unknown : s.backupActive ? warn('ACTIVE') : idle(context.trs('INACTIVE'))),
      d('ESP32', Icons.memory_rounded, switch (c.link.phase) {
        LinkPhase.connected when c.hasTelemetry => on(context.trs('CONNECTED')),
        LinkPhase.stale => warn('TIMEOUT'),
        LinkPhase.connecting || LinkPhase.connected => idle('CONNECTING'),
        _ => idle('DISCONNECTED'),
      }),
      d('Wi-Fi link', Icons.wifi_rounded, !live || s.wifiRssi == null
          ? (c.link.transport == 'Simulator' && live ? on(context.trs('SIMULATED')) : unknown)
          : s.wifiRssi! > -67
              ? on('${s.wifiRssi} dBm')
              : s.wifiRssi! > -80
                  ? warn('${s.wifiRssi} dBm')
                  : bad('${s.wifiRssi} dBm')),
      d('Voltage sensor', Icons.sensors_rounded, live ? sensor(s.voltageSensorStatus, s.sensors?.voltage) : unknown),
      d('Current sensor', Icons.sensors_rounded, live ? sensor(s.currentSensorStatus, s.sensors?.current) : unknown),
    ];

    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth > 600 ? 3 : 2;
      final w = (box.maxWidth - Space.sm * (cols - 1)) / cols;
      return Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: [for (final i in items) SizedBox(width: w, child: _DiagTile(i))],
      );
    });
  }
}

class _DiagTile extends StatelessWidget {
  const _DiagTile(this.d);
  final _Diag d;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = d.tone.color(p);
    return Semantics(
      label: '${d.label}: ${d.value}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: d.tone == Tone.critical ? color.withValues(alpha: 0.45) : p.border),
        ),
        child: Row(
          children: [
            Icon(d.icon, size: 18, color: p.textTertiary),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(context.trs(d.label).toUpperCase(), style: AppType.overline(p).copyWith(fontSize: 9, letterSpacing: 1), maxLines: 1),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      StatusDot(color: color, shape: d.shape, size: 6),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          d.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: d.tone == Tone.neutral ? p.textSecondary : color),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MeasurementChain extends StatelessWidget {
  const _MeasurementChain();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const steps = [
      ('AC waveform', 'Household 230 VAC / load current'),
      ('ZMPT101B · SCT-013', 'Voltage transformer module · current transformer (clamp)'),
      ('Signal conditioning', 'Bias to mid-rail, burden/scaling, anti-alias filtering'),
      ('ESP32 ADC', 'Synchronous sampling of both channels'),
      ('Digital processing', 'Vrms, Irms, P = mean(v·i), PF = P / (Vrms·Irms), f from zero crossings, ∫P dt'),
      ('Wi-Fi → App', 'Processed values only — the app never measures directly'),
    ];
    return AppCard(
      child: Column(
        children: [
          for (var i = 0; i < steps.length; i++)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 22,
                    child: Column(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          margin: const EdgeInsets.only(top: 4),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: p.accent, width: 2),
                            color: i == steps.length - 1 ? p.accent : Colors.transparent,
                          ),
                        ),
                        if (i < steps.length - 1) Expanded(child: Container(width: 1.5, color: p.borderStrong)),
                      ],
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(bottom: i < steps.length - 1 ? Space.md : 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(steps[i].$1, style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 2),
                          Text(steps[i].$2, style: Theme.of(context).textTheme.bodySmall),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _DeviceInfo extends StatelessWidget {
  const _DeviceInfo({required this.status, required this.live});
  final WallboxStatus status;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    String v(String? x) => live && x != null ? x : '—';
    final up = status.uptime;
    final rows = [
      ('Name', v(status.name)),
      ('Device ID', v(status.deviceId)),
      ('Firmware', v(status.firmwareVersion)),
      ('Current transformer', v(status.ctModel?.wire)),
      ('Current limit', v(status.currentLimitA == null ? null : '${status.currentLimitA!.toStringAsFixed(0)} A')),
      ('Uptime', v(up == null ? null : '${up.inDays}d ${up.inHours.remainder(24)}h ${up.inMinutes.remainder(60)}m')),
    ];
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.xs),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(border: i == rows.length - 1 ? null : Border(bottom: BorderSide(color: p.border))),
              child: Row(
                children: [
                  Text(rows[i].$1, style: Theme.of(context).textTheme.bodyMedium),
                  const Spacer(),
                  Text(rows[i].$2, style: AppType.mono(p).copyWith(color: p.textPrimary, fontSize: 12.5)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _EventLog extends StatelessWidget {
  const _EventLog({required this.events});
  final List<SystemEvent> events;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (events.isEmpty) {
      return AppCard(child: Text(context.trs('No events recorded yet.'), style: Theme.of(context).textTheme.bodyMedium));
    }
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
      child: Column(
        children: [
          for (final e in events)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: StatusDot(
                      size: 6,
                      color: switch (e.severity) {
                        EventSeverity.critical => p.critical,
                        EventSeverity.warning => p.warning,
                        EventSeverity.success => p.positive,
                        EventSeverity.info => p.textTertiary,
                      },
                      shape: switch (e.severity) {
                        EventSeverity.critical || EventSeverity.warning => IndicatorShape.triangle,
                        EventSeverity.success => IndicatorShape.filled,
                        EventSeverity.info => IndicatorShape.hollow,
                      },
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(child: Text(e.message, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.textPrimary))),
                  const SizedBox(width: Space.md),
                  Text(Fmt.timeSeconds(e.timestamp), style: AppType.mono(p).copyWith(fontSize: 11, color: p.textTertiary)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
