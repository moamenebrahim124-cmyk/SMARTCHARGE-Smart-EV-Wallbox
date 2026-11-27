import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/power_chart/session_chart.dart';
import '../../widgets/session_summary/session_widgets.dart';
import '../../widgets/status_chip/status_chip.dart';
import '../charging/stop_charging_dialog.dart';

/// Complete, self-explanatory view of one charging session. For the active
/// session it updates live; for past sessions it loads the stored profile.
class SessionDetailScreen extends StatefulWidget {
  const SessionDetailScreen({super.key, required this.sessionId, this.initial});

  final String sessionId;
  final ChargingSession? initial;

  @override
  State<SessionDetailScreen> createState() => _SessionDetailScreenState();
}

class _SessionDetailScreenState extends State<SessionDetailScreen> {
  late final WallboxController _c = context.wallbox;
  ChargingSession? _loaded;

  @override
  void initState() {
    super.initState();
    _loaded = widget.initial;
    if (!(widget.initial?.isActive ?? false)) _load();
  }

  Future<void> _load() async {
    final s = await _c.fetchSession(widget.sessionId);
    if (mounted && s != null) setState(() => _loaded = s);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ChargingSession?>(
      valueListenable: _c.activeSession,
      builder: (context, active, _) {
        final isLive = active?.sessionId == widget.sessionId;
        final s = isLive ? active! : _loaded;
        if (!isLive && (_loaded?.isActive ?? false)) {
          // Session just ended while open: fetch the final record.
          _loaded = _loaded!.copyWith(finalStatus: SessionFinalStatus.completed, endTime: DateTime.now());
          _load();
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(context.trs('Charging session')),
            actions: [
              if (s != null)
                Padding(
                  padding: const EdgeInsets.only(right: Space.lg),
                  child: Center(child: Text(s.sessionId, style: AppType.mono(context.palette))),
                ),
            ],
          ),
          body: s == null ? const Center(child: CircularProgressIndicator(strokeWidth: 2)) : _Body(session: s, live: isLive, controller: _c),
        );
      },
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.session, required this.live, required this.controller});

  final ChargingSession session;
  final bool live;
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = session;
    final tone = sessionStatusTone(s.finalStatus);
    final end = s.endTime ?? DateTime.now();
    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.xxxl),
      children: [
        // Summary
        Row(
          children: [
            StatusChip(
              label: live ? (controller.chargingStatus == ChargingStatus.paused ? 'Paused' : 'Charging') : sessionStatusLabel(s.finalStatus),
              tone: live ? (controller.chargingStatus == ChargingStatus.paused ? Tone.neutral : Tone.positive) : tone,
              shape: tone == Tone.positive ? IndicatorShape.filled : IndicatorShape.square,
            ),
            const Spacer(),
            Text(Fmt.relativeDay(s.startTime), style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
        const SizedBox(height: Space.xl),
        Text(context.trs('ENERGY CONSUMED'), style: AppType.overline(p)),
        const SizedBox(height: Space.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            AnimatedNumber(value: s.energyWh / 1000, format: (v) => s.energyMeasured ? v.toStringAsFixed(2) : '—', style: AppType.heroValue(p).copyWith(fontSize: 52)),
            const SizedBox(width: 6),
            Text('kWh', style: AppType.unit(p).copyWith(fontSize: 16)),
          ],
        ),
        const SizedBox(height: Space.xs),
        Text(
          '${Fmt.clock(s.duration())} of charging · ${Fmt.kw(s.averagePowerW)} on average',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: Space.xl),

        // Power curve
        AppCard(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.trs('ACTIVE POWER OVER SESSION'), style: AppType.overline(p)),
              const SizedBox(height: Space.lg),
              SessionChart(samples: s.powerProfile, start: s.startTime, end: end, color: p.accent),
            ],
          ),
        ),

        // Key figures
        const SectionHeader('Session figures'),
        AppCard(
          child: StatGrid(items: [
            StatItem(label: 'Duration', value: Fmt.clock(s.duration())),
            StatItem(label: context.trs('Energy'), value: s.energyMeasured ? (s.energyWh / 1000).toStringAsFixed(2) : '—', unit: 'kWh'),
            StatItem(label: context.trs('Average power'), value: (s.averagePowerW / 1000).toStringAsFixed(2), unit: 'kW'),
            StatItem(label: context.trs('Peak power'), value: (s.peakPowerW / 1000).toStringAsFixed(2), unit: 'kW'),
          ]),
        ),

        // Electrical
        SectionHeader(live ? 'Electrical · live' : 'Electrical · session average'),
        AppCard(
          child: live
              ? ValueListenableBuilder<ElectricalMeasurements?>(
                  valueListenable: controller.measurements,
                  builder: (context, m, _) => _Electrical(v: m?.voltage, i: m?.current, pf: m?.powerFactor, f: m?.frequency),
                )
              : _Electrical(v: s.averageVoltage, i: s.averageCurrent, pf: s.averagePowerFactor, f: s.averageFrequency),
        ),

        // Details
        const SectionHeader('Details'),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.xs),
          child: Column(
            children: [
              _Detail('Authentication', '${authMethodLabel(s.authenticationMethod)}${s.userLabel != null ? ' · ${s.userLabel}' : ''}'),
              _Detail('Session start', Fmt.dateTime(s.startTime)),
              _Detail('Session end', s.endTime == null ? 'In progress' : Fmt.dateTime(s.endTime!)),
              _Detail('Final status', live ? 'In progress' : sessionStatusLabel(s.finalStatus)),
              _Detail('Session ID', s.sessionId, mono: true, last: true),
            ],
          ),
        ),
        if (s.finalStatus == SessionFinalStatus.gridLoss) ...[
          const SizedBox(height: Space.md),
          Text(
            'This session ended because household grid power was lost. The wallbox electronics stayed on backup; the vehicle was not charged during the outage.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (live) ...[
          const SizedBox(height: Space.xxl),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: p.critical, side: BorderSide(color: p.critical.withValues(alpha: 0.55))),
            onPressed: () => showStopChargingDialog(context, controller),
            icon: const Icon(Icons.stop_rounded),
            label: const Text('STOP CHARGING'),
          ),
        ],
      ],
    );
  }
}

class _Electrical extends StatelessWidget {
  const _Electrical({this.v, this.i, this.pf, this.f});
  final double? v, i, pf, f;

  @override
  Widget build(BuildContext context) {
    return StatGrid(items: [
      StatItem(label: context.trs('Voltage RMS'), value: Fmt.fixed(v, 1), unit: 'V'),
      StatItem(label: context.trs('Current RMS'), value: Fmt.fixed(i, 2), unit: 'A'),
      StatItem(label: 'Power factor', value: Fmt.fixed(pf, 3)),
      StatItem(label: 'Frequency', value: Fmt.fixed(f, 2), unit: 'Hz'),
    ]);
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value, {this.mono = false, this.last = false});
  final String label;
  final String value;
  final bool mono;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 13),
      decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: p.border))),
      child: Row(
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: mono ? AppType.mono(p).copyWith(color: p.textPrimary) : Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ],
      ),
    );
  }
}
