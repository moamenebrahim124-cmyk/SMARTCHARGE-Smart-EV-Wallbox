import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/session_summary/session_widgets.dart';
import '../../widgets/status_chip/status_chip.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/banners/system_banners.dart';
import 'session_detail_screen.dart';

class SessionsScreen extends StatelessWidget {
  const SessionsScreen({super.key});

  void _open(BuildContext context, ChargingSession s) => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SessionDetailScreen(sessionId: s.sessionId, initial: s)),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.wallbox;
    final p = context.palette;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final sessions = c.sessions;
          final now = DateTime.now();
          final weekStart = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 6));
          final week = sessions.where((s) => s.startTime.isAfter(weekStart)).toList();
          final weekWh = week.where((s) => s.energyMeasured).fold<double>(0, (a, s) => a + s.energyWh);
          final weekTime = week.fold<Duration>(Duration.zero, (a, s) => a + s.duration());
          final maxWh = sessions.isEmpty ? 1.0 : sessions.map((s) => s.energyWh).reduce(math.max);

          // Group by day, preserving order (newest first).
          final groups = <String, List<ChargingSession>>{};
          for (final s in sessions) {
            groups.putIfAbsent(Fmt.relativeDay(s.startTime, now: now), () => []).add(s);
          }

          return RefreshIndicator(
            color: p.accent,
            backgroundColor: p.surface,
            onRefresh: c.refreshSessions,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(Space.gutter, Space.lg, Space.gutter, 0),
                  sliver: SliverList.list(children: [
                    Text(context.trs('Sessions'), style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: Space.xs),
                    Text(context.trs('Energy delivered by this wallbox'), style: Theme.of(context).textTheme.bodyMedium),
                    const SizedBox(height: Space.md),
                    SystemNotice(controller: c),
                    const SizedBox(height: Space.md),
                    ValueListenableBuilder<ChargingSession?>(
                      valueListenable: c.activeSession,
                      builder: (context, active, _) => active == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(bottom: Space.md),
                              child: _ActiveSessionCard(session: active, onTap: () => _open(context, active)),
                            ),
                    ),
                    AppCard(
                      child: StatGrid(columns: 3, items: [
                        StatItem(label: context.trs('Last 7 days'), value: (weekWh / 1000).toStringAsFixed(1), unit: 'kWh'),
                        StatItem(label: context.trs('Sessions'), value: '${week.length}'),
                        StatItem(label: context.trs('Duration'), value: '${weekTime.inHours}h ${weekTime.inMinutes.remainder(60)}m'),
                      ]),
                    ),
                  ]),
                ),
                if (c.sessionsLoading && sessions.isEmpty)
                  const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                else if (sessions.isEmpty && c.sessionsError)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.cloud_off_rounded, size: 40, color: p.textTertiary),
                        const SizedBox(height: Space.md),
                        Text(context.trs('Sessions could not be loaded'), style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: Space.md),
                        OutlinedButton(onPressed: c.refreshSessions, child: Text(context.trs('Retry'))),
                      ]),
                    ),
                  )
                else if (sessions.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(Space.xxxl),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.history_rounded, size: 40, color: p.textTertiary),
                            const SizedBox(height: Space.md),
                            Text(context.trs('No sessions yet'), style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: Space.xs),
                            Text(context.trs('Completed charging sessions appear here.'), style: Theme.of(context).textTheme.bodyMedium),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  for (final entry in groups.entries) ...[
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.gutter),
                      sliver: SliverToBoxAdapter(
                        child: SectionHeader(
                          entry.key,
                          trailing: Text(
                            '${Fmt.kwh(entry.value.fold<double>(0, (a, s) => a + s.energyWh))} · ${entry.value.length} '
                            '${entry.value.length == 1 ? 'session' : 'sessions'}',
                            style: AppType.overline(p).copyWith(letterSpacing: 0.6),
                          ),
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.gutter),
                      sliver: SliverList.separated(
                        itemCount: entry.value.length,
                        separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
                        itemBuilder: (context, i) => SessionTile(
                          session: entry.value[i],
                          maxEnergyWh: maxWh,
                          onTap: () => _open(context, entry.value[i]),
                        ),
                      ),
                    ),
                  ],
                const SliverToBoxAdapter(child: SizedBox(height: Space.xxxl)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ActiveSessionCard extends StatelessWidget {
  const _ActiveSessionCard({required this.session, required this.onTap});
  final ChargingSession session;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      onTap: onTap,
      borderColor: p.positive.withValues(alpha: 0.4),
      semanticLabel: 'Session in progress, ${Fmt.kwh(session.energyWh, digits: 2)}. Open details.',
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                StatusChip(label: context.trs('In progress'), tone: Tone.positive, dense: true),
                const SizedBox(height: Space.md),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    AnimatedNumber(
                      value: session.energyWh / 1000,
                      format: (v) => session.energyMeasured ? v.toStringAsFixed(2) : '—',
                      style: AppType.valueLarge(p),
                    ),
                    const SizedBox(width: 4),
                    Text('kWh', style: AppType.unit(p)),
                  ],
                ),
                const SizedBox(height: Space.xs),
                Text('Started ${Fmt.time(session.startTime)} · ${Fmt.clock(session.duration())}', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textTertiary),
        ],
      ),
    );
  }
}
