import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../state/mission_control.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import 'mission_control_screen.dart';

class ActionsModeBadge extends StatelessWidget {
  const ActionsModeBadge({super.key, required this.mode});
  final String mode;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return switch (mode) {
      'live' => DataBadge('LIVE COMMANDS', color: p.critical, tooltip: 'Approved actions are sent to the wallbox'),
      'disabled' => DataBadge('DISABLED', color: p.neutral, tooltip: 'Physical actions from Mission Control are disabled'),
      _ => const DataBadge('SIMULATION MODE', color: Color(0xFFB98BFF), tooltip: 'Approved actions are checked but NOT sent'),
    };
  }
}

class ProposalCard extends StatelessWidget {
  const ProposalCard({super.key, required this.proposal, required this.mode, this.onDecide});

  final McProposal proposal;
  final String mode;
  final Future<void> Function(String decision)? onDecide;

  Future<void> _approve(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Approve ${proposal.action}?'),
        content: Text(switch (mode) {
          'live' => 'The backend checks the wallbox state, then sends ${proposal.action} to the wallbox. '
              'The ESP32 validates it again and may reject it.',
          'disabled' => 'Physical actions are disabled on this server; the request will be blocked.',
          _ => 'Simulation mode: the request is checked against the live state but NOT sent to the wallbox.',
        }),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Approve')),
        ],
      ),
    );
    if (ok == true) await onDecide?.call('approve');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final pr = proposal;
    final pending = pr.status == 'pending';
    final outcome = switch (pr.status) {
      'sent' => switch (pr.command['status']) {
          'ok' => ('Executed by the wallbox', p.positive),
          'rejected' => ('Rejected by the wallbox: ${pr.command['reason'] ?? ''}', p.critical),
          'expired' => ('Not delivered in time (expired)', p.warning),
          _ => ('Sent — waiting for the wallbox', p.accent),
        },
      'simulated' => ('Not sent — simulation mode', const Color(0xFFB98BFF)),
      'blocked' => ('Blocked: ${pr.result['reason'] ?? 'safety check'}', p.warning),
      'rejected' => ('Rejected by you', p.neutral),
      'expired' => ('Expired without a decision', p.neutral),
      _ => ('Awaiting your approval', p.accent),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: AppCard(
        borderColor: pending ? p.accent.withValues(alpha: 0.5) : null,
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(
                switch (pr.action) { 'STOP' => Icons.stop_circle_outlined, 'PAUSE' => Icons.pause_circle_outline, _ => Icons.play_circle_outline },
                color: outcome.$2,
              ),
              const SizedBox(width: Space.sm),
              Expanded(child: Text('${pr.action} charging', style: Theme.of(context).textTheme.titleSmall)),
              Text('AI proposal', style: Theme.of(context).textTheme.bodySmall),
            ]),
            if (pr.reason != null && pr.reason!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(pr.reason!, style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 6),
            Text(outcome.$1, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: outcome.$2, fontWeight: FontWeight.w600)),
            if (pending && onDecide != null) ...[
              const SizedBox(height: Space.sm),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => onDecide!('reject'), child: const Text('Reject'))),
                const SizedBox(width: Space.sm),
                Expanded(child: FilledButton(onPressed: () => _approve(context), child: const Text('Approve'))),
              ]),
              if (pr.expiresAt != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Expires ${Fmt.time(pr.expiresAt!)}', style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class MissionCard extends StatelessWidget {
  const MissionCard({super.key, required this.mission, required this.onAction});

  final McMission mission;
  final Future<void> Function(String action) onAction;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final m = mission;
    final t = Theme.of(context).textTheme;
    final tone = switch (m.status) {
      'ACTIVE' => m.atRisk ? p.warning : p.positive,
      'NEEDS_INTERVENTION' || 'FAILED' => p.critical,
      'COMPLETED' => p.positive,
      'CANCELLED' => p.neutral,
      _ => p.accent,
    };
    final target = m.targetWh;
    final done = m.deliveredWh;
    final plan = m.plan;
    final canApprove = m.status == 'AWAITING_APPROVAL' && plan?.recommended != null;
    return AppCard(
      borderColor: tone.withValues(alpha: 0.4),
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text(
                switch (m.goal) { 'DEPART_BY' => 'Ready by departure', 'WINDOW' => 'Charge in a time window', _ => 'Feasibility estimate' },
                style: t.titleSmall,
              ),
            ),
            DataBadge(m.status.replaceAll('_', ' '), color: tone),
          ]),
          const SizedBox(height: 4),
          Wrap(spacing: Space.md, runSpacing: 2, children: [
            if (target != null) Text('Target ${Fmt.kwh(target, digits: 1)}${m.targetBasis == 'USER_SOC_ESTIMATE' ? ' (from battery %)' : ''}', style: t.bodySmall),
            if (m.deadline != null) Text('By ${fmtWhen(m.deadline)}', style: t.bodySmall),
            if (m.powerW != null) Text('Power ${Fmt.kw(m.powerW!)} · ${_basis(m.powerBasis)}', style: t.bodySmall),
            Text('by ${m.createdBy}', style: t.bodySmall),
          ]),
          if (m.statusReason != null) ...[
            const SizedBox(height: 4),
            Text(m.statusReason!, style: t.bodySmall?.copyWith(color: tone)),
          ],
          if (target != null && done != null && (m.status == 'ACTIVE' || m.status == 'PAUSED' || m.status == 'NEEDS_INTERVENTION' || m.status == 'COMPLETED')) ...[
            const SizedBox(height: Space.sm),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: (done / target).clamp(0.0, 1.0), minHeight: 6, color: tone, backgroundColor: p.surfaceSunken),
            ),
            const SizedBox(height: 2),
            Row(children: [
              Text('${Fmt.kwh(done, digits: 2)} delivered', style: t.bodySmall),
              const SizedBox(width: Space.sm),
              DataBadge.wire(m.dataProvenance ?? 'UNKNOWN', p),
              if (m.atRisk) ...[const SizedBox(width: Space.sm), DataBadge('AT RISK', color: p.warning)],
            ]),
          ],
          if (plan != null) ...[
            const SizedBox(height: Space.sm),
            PlanTable(plan: plan),
          ],
          if (m.assumptions.isNotEmpty || (plan?.results.isNotEmpty ?? false))
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                title: Text('Assumptions & method', style: t.bodySmall?.copyWith(color: p.accent)),
                children: [
                  for (final a in {...m.assumptions, ...?plan?.results.expand((r) => r.assumptions), ...?plan?.results.expand((r) => r.warnings)})
                    Align(alignment: Alignment.centerLeft, child: Text('• $a', style: t.bodySmall)),
                  for (final n in plan?.notes ?? const <String>[])
                    Align(alignment: Alignment.centerLeft, child: Text('• $n', style: t.bodySmall)),
                ],
                ),
              ),
            ),
          Wrap(spacing: Space.sm, children: [
            if (m.status == 'AWAITING_APPROVAL')
              FilledButton(onPressed: canApprove ? () => onAction('approve') : null, child: const Text('Approve & monitor')),
            if (m.status == 'ACTIVE') OutlinedButton(onPressed: () => onAction('pause'), child: const Text('Pause mission')),
            if (m.status == 'PAUSED' || m.status == 'NEEDS_INTERVENTION')
              FilledButton(onPressed: () => onAction('resume'), child: const Text('Resume mission')),
            if (m.isOpen) TextButton(onPressed: () => onAction('cancel'), child: const Text('Cancel')),
          ]),
          if (m.status == 'AWAITING_APPROVAL' || m.status == 'ACTIVE')
            Text(
              'Missions monitor progress; they do not start charging. Start with your RFID card at the wallbox.',
              style: t.bodySmall?.copyWith(fontSize: 11),
            ),
        ],
      ),
    );
  }

  static String _basis(String? b) => switch (b) {
        'MEASURED_REAL' => 'measured',
        'MEASURED_UNVERIFIED' => 'measured, unverified',
        'MEASURED_SIMULATED' => 'simulated meter',
        'HISTORY' => 'from history',
        'HISTORY_SIMULATED' => 'from simulated history',
        'USER' => 'your value',
        _ => 'unknown',
      };
}

/// Digital Twin comparison — always labelled SIMULATED.
class PlanTable extends StatelessWidget {
  const PlanTable({super.key, required this.plan});
  final McPlan plan;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(Space.sm),
      decoration: BoxDecoration(color: p.surfaceSunken, borderRadius: BorderRadius.circular(Radii.sm)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text('DIGITAL TWIN', style: AppType.overline(p).copyWith(fontSize: 9)),
            const SizedBox(width: Space.sm),
            DataBadge(context.trs('SIMULATED'), color: Color(0xFFB98BFF)),
          ]),
          const SizedBox(height: 6),
          for (final r in plan.results)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 78,
                    child: Row(children: [
                      Icon(r.feasible ? Icons.check_circle_rounded : Icons.cancel_outlined, size: 14, color: r.feasible ? p.positive : p.textTertiary),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(r.strategy,
                            style: t.bodySmall?.copyWith(fontWeight: plan.recommended == r.strategy ? FontWeight.w800 : null, color: p.textPrimary)),
                      ),
                    ]),
                  ),
                  Expanded(
                    child: Text(
                      r.feasible
                          ? 'Start ${fmtWhen(r.start)} → done ${fmtWhen(r.completion)}'
                              '${r.cost != null ? ' · ≈${r.cost!.toStringAsFixed(2)} ${r.currency ?? ''}' : ''}'
                              '${r.worstCaseFeasible ? '' : ' · tight at low power'}'
                          : _why(r),
                      style: t.bodySmall,
                    ),
                  ),
                  if (plan.recommended == r.strategy) DataBadge('PICK', color: p.accent),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _why(McStrategyResult r) => switch (r.reason) {
        'NO_TIME_OF_USE_TARIFF' => 'Not applicable — no time-of-use tariff configured',
        'NO_DEADLINE' => 'Not applicable — no deadline',
        'NO_WINDOW' => 'Not applicable — no window',
        'TARGET_NOT_REACHED_BEFORE_DEADLINE' => 'Misses the target before the deadline',
        'CONSTRAINT_VIOLATION' => r.violations.isNotEmpty ? r.violations.first : 'Violates a constraint',
        _ => r.reason ?? 'Not feasible',
      };
}

class ChatBubble extends StatelessWidget {
  const ChatBubble({super.key, required this.entry});
  final ChatEntry entry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = entry.role == ChatRole.user;
    final err = entry.role == ChatRole.error;
    final color = user ? p.accent.withValues(alpha: 0.14) : (err ? p.critical.withValues(alpha: 0.08) : p.surface);
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: Space.sm),
        constraints: const BoxConstraints(maxWidth: 520),
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: err ? p.critical.withValues(alpha: 0.4) : p.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(entry.text.isEmpty ? '(no text)' : entry.text, style: Theme.of(context).textTheme.bodyMedium),
            if (entry.incomplete != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Answer may be incomplete (${entry.incomplete}).', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.warning)),
              ),
            if (entry.evidence.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('Data used:', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSecondary)),
                for (final ev in entry.evidence)
                  Container(
                    key: ValueKey('evidence-${ev.source}-${ev.provenance}'),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _provenanceColor(p, ev.provenance).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: _provenanceColor(p, ev.provenance).withValues(alpha: 0.5)),
                    ),
                    child: Text('${ev.label} · ${_provenanceLabel(ev.provenance)}', style: AppType.mono(p).copyWith(fontSize: 10)),
                  ),
              ]),
            ],
            if (entry.toolCalls.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              Wrap(spacing: 4, runSpacing: 4, children: [
                for (final tc in entry.toolCalls)
                  Tooltip(
                    message: '${tc.kind} · ${tc.ok ? 'ok' : 'failed / rejected'}',
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.surfaceSunken,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: tc.ok ? p.border : p.warning.withValues(alpha: 0.5)),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(
                          switch (tc.kind) {
                            'SIMULATE' => Icons.science_outlined,
                            'MISSION' => Icons.flag_outlined,
                            'PHYSICAL_REQUEST' => Icons.front_hand_outlined,
                            _ => Icons.search_rounded,
                          },
                          size: 11,
                          color: tc.ok ? p.textSecondary : p.warning,
                        ),
                        const SizedBox(width: 3),
                        Text(tc.name, style: AppType.mono(p).copyWith(fontSize: 10)),
                      ]),
                    ),
                  ),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}

class DiagnosisPanel extends StatelessWidget {
  const DiagnosisPanel({super.key, required this.diagnosis, required this.onRun});
  final McDiagnosis? diagnosis;
  final Future<void> Function() onRun;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final d = diagnosis;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text('Deterministic checks on the latest telemetry and recorded state changes.', style: t.bodySmall)),
            OutlinedButton(onPressed: onRun, child: Text(d == null ? 'Run' : 'Re-run')),
          ]),
          if (d != null) ...[
            const SizedBox(height: Space.sm),
            Text(d.basis, style: t.bodySmall?.copyWith(fontSize: 11)),
            for (final f in d.findings)
              Padding(
                padding: const EdgeInsets.only(top: Space.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      DataBadge(
                        f.classification.replaceAll('_', ' '),
                        color: switch (f.classification) {
                          'CONFIRMED_FAULT' => p.critical,
                          'HARDWARE_INSPECTION_REQUIRED' => p.warning,
                          'PROBABLE_CAUSE' => p.accent,
                          _ => p.neutral,
                        },
                      ),
                      const SizedBox(width: Space.sm),
                      Text('confidence: ${f.confidence}', style: t.bodySmall?.copyWith(fontSize: 11)),
                    ]),
                    const SizedBox(height: 3),
                    Text(f.summary, style: t.bodyMedium),
                    for (final e in f.evidence) Text('evidence: $e', style: AppType.mono(p).copyWith(fontSize: 10.5)),
                    for (final s in f.nextSteps) Text('→ $s', style: t.bodySmall),
                  ],
                ),
              ),
            const SizedBox(height: Space.sm),
            Text(d.disclaimer, style: t.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
          ],
        ],
      ),
    );
  }
}

class AuditPanel extends StatelessWidget {
  const AuditPanel({super.key, required this.entries, required this.onLoad});
  final List<McAuditEntry> entries;
  final Future<void> Function() onLoad;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = context.palette;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text('Who requested what, the validated result and rejection reasons.', style: t.bodySmall)),
            OutlinedButton(onPressed: onLoad, child: Text(entries.isEmpty ? 'Load' : 'Reload')),
          ]),
          for (final e in entries.take(30))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                SizedBox(width: 44, child: Text(e.at == null ? '—' : Fmt.time(e.at!), style: AppType.mono(p).copyWith(fontSize: 10.5))),
                SizedBox(width: 48, child: Text(e.actor, style: t.bodySmall?.copyWith(fontSize: 11))),
                Expanded(child: Text(e.action, style: AppType.mono(p).copyWith(fontSize: 10.5), overflow: TextOverflow.ellipsis)),
                Text(
                  e.outcome,
                  style: t.bodySmall?.copyWith(
                    fontSize: 11,
                    color: switch (e.outcome) { 'ok' => p.positive, 'rejected' || 'error' => p.critical, _ => p.accent },
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}

/// Colour of an evidence chip: measured (green) vs uncalibrated/estimate (amber)
/// vs simulated (accent) vs user input (neutral) vs unknown (red).
Color _provenanceColor(AppPalette p, String provenance) => switch (provenance) {
      'REAL' => p.positive,
      'UNVERIFIED' || 'ESTIMATE' => p.warning,
      'SIMULATED' => p.accent,
      'USER_ENTERED' => p.neutral,
      _ => p.critical,
    };

String _provenanceLabel(String provenance) => switch (provenance) {
      'REAL' => 'measured',
      'UNVERIFIED' => 'measured, uncalibrated',
      'SIMULATED' => 'SIMULATED',
      'USER_ENTERED' => 'your input',
      'ESTIMATE' => '≈ estimate',
      _ => 'unavailable',
    };
