import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/constants/brand.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../state/app_settings.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/brand/brand_mark.dart';
import '../../widgets/brand/wallbox_glyph.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/status_chip/status_chip.dart';
import '../settings/connection_screen.dart';
import '../shell/app_shell.dart';
import '../simulator/simulation_banner.dart';

/// Welcome / connection: shows which physical charger the app is paired
/// with and whether it is reachable before entering the dashboard.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  static ({String label, String caption, Tone tone}) headline(WallboxController c) {
    final s = displayStateOf(c);
    return switch (s) {
      DisplayState.connecting => (label: 'WALLBOX CONNECTING', caption: 'Establishing a secure local link…', tone: Tone.accent),
      DisplayState.offline || DisplayState.commTimeout =>
        (label: 'WALLBOX OFFLINE', caption: 'Check that your phone is on the wallbox Wi-Fi.', tone: Tone.neutral),
      DisplayState.available || DisplayState.completed =>
        (label: 'READY', caption: 'Tap your RFID card to start a session.', tone: Tone.accent),
      DisplayState.rfidRequired || DisplayState.authenticating =>
        (label: 'AUTHENTICATION REQUIRED', caption: 'Tap your RFID card on the wallbox reader.', tone: Tone.accent),
      _ => (label: visualOf(s).label, caption: visualOf(s).caption, tone: visualOf(s).tone),
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wallbox;
    final p = context.palette;
    return Scaffold(
      appBar: context.settings.connectionMode == ConnectionMode.simulator
          ? const PreferredSize(preferredSize: Size.fromHeight(30), child: SimulationModeBanner())
          : null,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: c,
          builder: (context, _) {
            final h = headline(c);
            final tone = h.tone.color(p);
            final live = c.isLive;
            final st = c.status;
            return LayoutBuilder(builder: (context, box) {
              final compact = box.maxHeight < 700;
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: Space.gutter),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: IntrinsicHeight(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: Space.xl),
                        Row(
                          children: [
                            const BrandMark(size: 30),
                            const SizedBox(width: Space.md),
                            const Wordmark(fontSize: 15),
                            const Spacer(),
                            IconButton(
                              tooltip: context.trs('Connection settings'),
                              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ConnectionScreen())),
                              icon: const Icon(Icons.tune_rounded),
                            ),
                          ],
                        ),
                        SizedBox(height: compact ? Space.xl : Space.huge),
                        Center(child: WallboxGlyph(light: tone, width: compact ? 100 : 128, breathing: live || c.link.phase == LinkPhase.connecting)),
                        SizedBox(height: compact ? Space.xl : Space.xxxl),
                        Text(
                          live ? st.name : 'Your wallbox',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                        const SizedBox(height: Space.md),
                        Center(
                          child: AnimatedSwitcher(
                            duration: Motion.base,
                            child: StatusChip(
                              key: ValueKey(h.label),
                              label: context.trs(h.label),
                              tone: h.tone,
                              shape: live ? IndicatorShape.filled : IndicatorShape.hollow,
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        Text(context.trs(h.caption), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
                        const SizedBox(height: Space.xxl),
                        AppCard(
                          child: Column(
                            children: [
                              _Row('Wallbox ID', live ? st.deviceId : '—', mono: true),
                              _Row(context.trs('Connection'), switch (c.link.phase) {
                                LinkPhase.connected => 'Connected · ${c.link.transport}',
                                LinkPhase.connecting => 'Connecting…',
                                LinkPhase.stale => 'No data',
                                _ => 'Not reachable',
                              }),
                              _Row('RFID reader', !live ? '—' : switch (st.rfidState) {
                                RfidState.ready => context.trs('Ready'),
                                RfidState.authenticated => 'Card verified',
                                RfidState.denied => 'Card denied',
                                RfidState.error => 'Unavailable',
                              }),
                              _Row('Grid power', !live ? '—' : (st.gridAvailable ? context.trs('Online') : context.trs('No AC')), last: true),
                            ],
                          ),
                        ),
                        const Spacer(),
                        const SizedBox(height: Space.xxl),
                        FilledButton(
                          onPressed: live
                              ? () => Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
                                    transitionDuration: Motion.slow,
                                    pageBuilder: (_, _, _) => const AppShell(),
                                    transitionsBuilder: (_, a, _, child) => FadeTransition(
                                      opacity: a,
                                      child: ScaleTransition(scale: Tween(begin: 1.02, end: 1.0).animate(a), child: child),
                                    ),
                                  ))
                              : null,
                          child: Text(live ? 'OPEN DASHBOARD' : 'WAITING FOR WALLBOX'),
                        ),
                        const SizedBox(height: Space.sm),
                        if (!live && c.link.phase != LinkPhase.connecting)
                          TextButton(onPressed: () => context.services.connect(), child: Text(context.trs('Retry connection'))),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: Space.md),
                          child: Text(
                            '${Brand.displayName} ${Brand.appVersion} · ${c.service?.transportLabel ?? ''}',
                            textAlign: TextAlign.center,
                            style: AppType.overline(p).copyWith(letterSpacing: 0.8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            });
          },
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value, {this.mono = false, this.last = false});

  final String label;
  final String value;
  final bool mono;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: p.border))),
      child: Row(
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: mono ? AppType.mono(p).copyWith(color: p.textPrimary, fontSize: 13) : Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ],
      ),
    );
  }
}
