import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/app_settings.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/banners/system_banners.dart';
import '../../widgets/brand/brand_mark.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/power_chart/live_chart.dart';
import '../../widgets/power_source/power_sources_strip.dart';
import '../../widgets/status_chip/status_chip.dart';
import '../demo/demo_tour_screen.dart';
import '../simulator/simulator_panel.dart';
import 'charging_actions.dart';
import 'hero_section.dart';
import 'measurements_grid.dart';
import 'session_strip.dart';

/// Hierarchy: status → power → state → session energy → controls →
/// power domains → measurements → trace.
class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wallbox;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final state = displayStateOf(c);
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _Header(controller: c)),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: Space.gutter),
                sliver: SliverList.list(
                  children: [
                    NoLoadTestBanner(controller: c),
                    SystemNotice(controller: c),
                    if (!c.isLive && context.settings.connectionMode != ConnectionMode.simulator) const SimulationFallbackCard(),
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: HeroSection(controller: c, state: state),
                      ),
                    ),
                    const SizedBox(height: Space.xxl),
                    SessionStrip(controller: c),
                    const SizedBox(height: Space.md),
                    ChargingActions(controller: c, state: state),
                    const SizedBox(height: Space.md),
                    PowerSourcesStrip(
                      status: c.status,
                      live: c.isLive,
                      charging: c.chargingStatus == ChargingStatus.charging,
                    ),
                    SectionHeader(
                      'Electrical measurements',
                      trailing: Text(context.trs('COMPUTED BY ESP32'), style: AppType.overline(context.palette).copyWith(fontSize: 9)),
                    ),
                    MeasurementsGrid(controller: c, live: c.isLive),
                    SectionHeader(context.trs('Live trace')),
                    LiveChartCard(history: c.history, live: c.isLive),
                    const SizedBox(height: Space.xxxl),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.controller});
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = controller;
    final live = c.isLive;
    final (label, tone) = switch (c.link.phase) {
      LinkPhase.connected when live => ('Live · ${c.link.transport}', Tone.positive),
      LinkPhase.connected || LinkPhase.connecting => ('Connecting', Tone.accent),
      LinkPhase.stale => ('No data', Tone.warning),
      _ => ('Offline', Tone.neutral),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.gutter, Space.md, Space.sm, Space.lg),
      child: Row(
        children: [
          const BrandMark(size: 34),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.hasTelemetry ? c.status.name : 'Wallbox',
                  style: Theme.of(context).textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    StatusDot(
                      color: tone.color(p),
                      shape: live ? IndicatorShape.filled : IndicatorShape.hollow,
                      size: 6,
                      glow: live,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '$label${c.hasTelemetry ? ' · ${c.status.deviceId}' : ''}',
                        style: Theme.of(context).textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _EventsBell(controller: c),
          if (c.simulator != null)
            IconButton(
              tooltip: 'Simulator controls',
              onPressed: () => showSimulatorPanel(context),
              icon: const Icon(Icons.science_outlined),
            ),
        ],
      ),
    );
  }
}

/// Recent wallbox events (from the ESP32 event log / live events).
class _EventsBell extends StatelessWidget {
  const _EventsBell({required this.controller});
  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final recent = controller.events.where((e) =>
        e.severity == EventSeverity.critical && DateTime.now().difference(e.timestamp) < const Duration(minutes: 30));
    return IconButton(
      tooltip: 'Wallbox events',
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) {
          final events = controller.events.take(30).toList();
          if (events.isEmpty) {
            return Padding(padding: const EdgeInsets.all(Space.xxl), child: Text(context.trs('No events reported by the wallbox yet.')));
          }
          return ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.xxl),
            itemCount: events.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: p.border),
            itemBuilder: (context, i) {
              final e = events[i];
              final color = switch (e.severity) {
                EventSeverity.critical => p.critical,
                EventSeverity.warning => p.warning,
                EventSeverity.success => p.positive,
                EventSeverity.info => p.accent,
              };
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: StatusDot(color: color, size: 8),
                title: Text(e.message),
                trailing: Text(Fmt.time(e.timestamp), style: Theme.of(context).textTheme.bodySmall),
              );
            },
          );
        },
      ),
      icon: Badge(
        isLabelVisible: recent.isNotEmpty,
        backgroundColor: p.critical,
        smallSize: 8,
        child: const Icon(Icons.notifications_none_rounded),
      ),
    );
  }
}


/// One-tap fallback for a live demo (defense): shown while the REAL wallbox is not live.
/// Switches the app to the in-app Simulator and opens the guided tour. Everything there is
/// labelled SIMULATION; it never sends anything to the real wallbox, and real readings are
/// never replaced by simulated ones (the real connection is simply not used until switched back
/// in Settings > Connection).
class SimulationFallbackCard extends StatelessWidget {
  const SimulationFallbackCard({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: AppCard(
        key: const Key('simulationFallback'),
        borderColor: p.accent.withValues(alpha: 0.4),
        onTap: () async {
          final svc = context.services;
          svc.settings.connectionMode = ConnectionMode.simulator;
          await svc.connect();
          if (context.mounted) await openDemoTour(context);
        },
        child: Row(children: [
          Icon(Icons.science_outlined, color: p.accent),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.trs('Wallbox not responding?'), style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 2),
              Text(context.trs('Tap to run the SIMULATION demo (no real hardware, every value labelled SIMULATION).'),
                  style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textSecondary),
        ]),
      ),
    );
  }
}
