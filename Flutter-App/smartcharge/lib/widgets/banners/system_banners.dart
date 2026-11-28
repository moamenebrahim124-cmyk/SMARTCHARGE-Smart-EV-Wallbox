import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../common/status_presentation.dart';

/// Generic prominent notice with a tone-colored accent edge.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    this.lines = const [],
    this.footnote,
    this.action,
  });

  final Tone tone;
  final IconData icon;
  final String title;
  final List<(IconData, String)> lines;
  final String? footnote;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = tone.color(p);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        decoration: BoxDecoration(
          color: Color.alphaBlend(c.withValues(alpha: 0.07), p.surface),
          borderRadius: Radii.card,
          border: Border.all(color: c.withValues(alpha: 0.45)),
        ),
        padding: const EdgeInsets.all(Space.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(Radii.sm)),
              child: Icon(icon, color: c, size: 22),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: 1.3, color: c)),
                  for (final (ic, text) in lines) ...[
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Icon(ic, size: 15, color: p.textSecondary),
                        const SizedBox(width: 7),
                        Expanded(child: Text(text, style: Theme.of(context).textTheme.titleSmall)),
                      ],
                    ),
                  ],
                  if (footnote != null) ...[
                    const SizedBox(height: Space.sm),
                    Text(footnote!, style: Theme.of(context).textTheme.bodySmall),
                  ],
                  if (action != null) ...[const SizedBox(height: Space.md), action!],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Picks the single most important system notice for the current state.
/// Priority: link problems → grid loss → grid restored → faults.
class SystemNotice extends StatelessWidget {
  const SystemNotice({super.key, required this.controller});

  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    final child = _pick(context);
    return AnimatedSize(
      duration: Motion.base,
      curve: Motion.standard,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: Motion.base,
        switchInCurve: Motion.standard,
        transitionBuilder: (c, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(position: Tween(begin: const Offset(0, -0.06), end: Offset.zero).animate(a), child: c),
        ),
        child: child == null
            ? const SizedBox(width: double.infinity, key: ValueKey('none'))
            : Padding(key: ValueKey(child.key), padding: const EdgeInsets.only(bottom: Space.lg), child: child),
      ),
    );
  }

  Widget? _pick(BuildContext context) {
    final c = controller;
    final state = displayStateOf(c);
    if (state == DisplayState.offline) {
      final retry = c.link.retryIn;
      return NoticeBanner(
        key: const ValueKey('offline'),
        tone: Tone.neutral,
        icon: Icons.wifi_off_rounded,
        title: context.trs('WALLBOX OFFLINE'),
        lines: const [(Icons.info_outline_rounded, 'The app can’t reach the wallbox')],
        footnote: retry != null
            ? 'Retrying in ${retry.inSeconds}s. Make sure your phone is on the wallbox Wi-Fi.'
            : 'Make sure your phone is on the same Wi-Fi as the wallbox.',
        action: TextButton.icon(
          onPressed: () => context.services.connect(),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(context.trs('Retry now')),
        ),
      );
    }
    if (state == DisplayState.commTimeout) {
      final last = c.link.lastFrameAt;
      return NoticeBanner(
        key: const ValueKey('stale'),
        tone: Tone.warning,
        icon: Icons.sync_problem_rounded,
        title: context.trs('CONNECTION INTERRUPTED'),
        lines: const [(Icons.pause_circle_outline_rounded, 'Values below are paused')],
        footnote: 'Last update ${last == null ? 'unknown' : Fmt.ago(last)}. '
            'The wallbox keeps controlling charging on its own.',
      );
    }
    if (!c.hasTelemetry) return null;
    if (!c.status.gridAvailable) {
      return NoticeBanner(
        key: ValueKey('grid'),
        tone: Tone.warning,
        icon: Icons.power_off_rounded,
        title: context.trs('GRID POWER LOST'),
        lines: [
          (Icons.stop_circle_outlined, 'Charging stopped'),
          (Icons.memory_rounded, 'Electronics backup active'),
        ],
        footnote: 'EV charging is unavailable until grid power returns. '
            'The backup battery powers only the wallbox electronics — never the vehicle.',
      );
    }
    if (c.showGridRestored) {
      return NoticeBanner(
        key: ValueKey('restored'),
        tone: Tone.positive,
        icon: Icons.power_rounded,
        title: context.trs('GRID POWER RESTORED'),
        lines: [(Icons.check_circle_outline_rounded, 'Wallbox ready')],
        footnote: 'Charging does not resume automatically. Start a new session when you’re ready.',
      );
    }
    // Run 6 undervoltage policy: < 195 V for 10 s pauses; resumes at >= 200 V for 30 s.
    final uv = c.status.undervoltage;
    if (uv != null && (uv.active || uv.pausedByUndervoltage)) {
      final v = c.measurements.value?.voltage;
      return NoticeBanner(
        key: const ValueKey('undervoltage'),
        tone: Tone.warning,
        icon: Icons.electric_bolt_outlined,
        title: context.trs('LOW SUPPLY VOLTAGE'),
        lines: [
          (Icons.pause_circle_outline_rounded, uv.pausedByUndervoltage ? 'Charging paused' : 'Charging not allowed'),
          if (v != null) (Icons.speed_rounded, 'Supply ${v.toStringAsFixed(0)} V'),
        ],
        footnote: '${uv.summary}. Resumes automatically once the voltage is back. '
            'The VA-Protector cuts the supply at 190 V.',
      );
    }
    // Run 6 comm-loss policy: the box synced its offline buffer after an outage.
    if (c.status.deviceLink == 'RECONNECTED') {
      return NoticeBanner(
        key: const ValueKey('reconnected'),
        tone: Tone.positive,
        icon: Icons.sync_rounded,
        title: context.trs('RECONNECTED'),
        lines: const [(Icons.cloud_sync_outlined, 'Syncing data recorded while offline')],
        footnote: 'Remote control is enabled again once the sync is done. Charging continued locally during the outage.',
      );
    }
    final faults = c.faults.toList()..sort((a, b) => a.index.compareTo(b.index));
    if (faults.isNotEmpty) {
      final msg = faultMessage(faults.first);
      final latched = faults.any((f) => f == FaultCode.overcurrent || f == FaultCode.invalidMeasurement);
      return NoticeBanner(
        key: ValueKey('fault-${faults.first.wire}'),
        tone: faults.first == FaultCode.rfidReader ? Tone.warning : Tone.critical,
        icon: Icons.error_outline_rounded,
        title: context.trs(msg.title).toUpperCase(),
        footnote: faults.length > 1 ? '${msg.body}\n+${faults.length - 1} more — see Charger.' : msg.body,
        action: latched
            ? TextButton.icon(
                onPressed: () async {
                  final r = await c.clearFaults();
                  if (!r.ok && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rejectionMessage(r.rejection!))));
                  }
                },
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: Text(context.trs('Reset fault')),
              )
            : null,
      );
    }
    return null;
  }
}

/// Small helper used on the charger screen for fault lists.
class FaultRow extends StatelessWidget {
  const FaultRow(this.fault, {super.key});
  final FaultCode fault;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final m = faultMessage(fault);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: p.critical),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.title, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(m.body, style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 2),
                Text('Code ${fault.wire}', style: AppType.mono(p).copyWith(fontSize: 10.5, color: p.textTertiary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// fw v1.8.0 no-load contactor test build (`device.demo == true`): the wallbox
/// switches only the contactor coil, outputs 2/4 are disconnected, so the app must
/// never present this as EV charging.
class NoLoadTestBanner extends StatelessWidget {
  const NoLoadTestBanner({super.key, required this.controller});

  final WallboxController controller;

  @override
  Widget build(BuildContext context) {
    if (!controller.isLive || !controller.status.demoMode) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.lg),
      child: NoticeBanner(
        key: const ValueKey('noLoadTest'),
        tone: Tone.warning,
        icon: Icons.science_outlined,
        title: context.trs('NO-LOAD CONTACTOR TEST'),
        lines: const [
          (Icons.power_off_rounded, 'Not an EV charger: contactor outputs are disconnected'),
          (Icons.touch_app_rounded, '"Charging" here only means the contactor coil is ON'),
        ],
        footnote: 'SMARTCHARGE v1.8.0 test build. No energy is delivered; current is uncalibrated.',
      ),
    );
  }
}
