import 'package:flutter/material.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../state/mission_control.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../settings/connection_screen.dart';
import 'local_missions_section.dart';
import 'mission_form_sheet.dart';
import 'offline_ask_card.dart';
import 'mission_widgets.dart';

/// AI Mission Control: live data quality, missions (Digital Twin plans),
/// AI action approvals, the agent chat, diagnosis and audit history.
///
/// Everything here goes through the cloud backend with the app token; the
/// agent can only propose physical actions — the user approves them here, and
/// the backend and the ESP32 validate them again.
class MissionControlScreen extends StatefulWidget {
  const MissionControlScreen({super.key});

  @override
  State<MissionControlScreen> createState() => _MissionControlScreenState();
}

class _MissionControlScreenState extends State<MissionControlScreen> {
  final _input = TextEditingController();
  MissionControlState? _mc;
  bool _watching = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mc ??= context.missionControl;
    // Poll only while this tab is visible (hidden tabs run with TickerMode off).
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_watching) {
      _mc!.watch();
      _watching = true;
    } else if (!visible && _watching) {
      _mc!.unwatch();
      _watching = false;
    }
  }

  @override
  void dispose() {
    if (_watching) _mc?.unwatch();
    _input.dispose();
    super.dispose();
  }

  void _snack(String? msg) {
    if (msg != null && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _send([String? preset]) async {
    final text = preset ?? _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    FocusScope.of(context).unfocus();
    await _mc!.ask(text);
  }

  @override
  Widget build(BuildContext context) {
    final mc = context.missionControl;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: mc,
        builder: (context, _) {
          final p = context.palette;
          return RefreshIndicator(
            onRefresh: mc.refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Space.gutter, Space.md, Space.gutter, Space.huge),
              children: [
                _Header(mc: mc),
                const SizedBox(height: Space.lg),
                // Demo Mode: missions and questions also work offline (validated locally / Offline AI).
                const LocalMissionsSection(),
                if (!mc.paired) ...[
                  const _NotPaired(),
                  const SectionHeader('Ask the charging agent'),
                  const OfflineAskCard(),
                ] else ...[
                  if (mc.error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: Space.md),
                      child: NoticeCard(icon: Icons.cloud_off_rounded, color: p.warning, text: mc.error!),
                    ),
                  _LiveCard(mc: mc),
                  if (mc.pendingProposals.isNotEmpty || mc.proposals.isNotEmpty) ...[
                    SectionHeader('Action approvals', trailing: ActionsModeBadge(mode: mc.actionsMode)),
                    for (final pr in mc.pendingProposals)
                      ProposalCard(proposal: pr, mode: mc.actionsMode, onDecide: (d) async => _snack(await mc.decide(pr.id, d))),
                    for (final pr in mc.proposals.where((x) => x.status != 'pending').take(3)) ProposalCard(proposal: pr, mode: mc.actionsMode),
                  ],
                  SectionHeader(
                    'Charging missions',
                    trailing: TextButton.icon(
                      onPressed: () async => _snack(await showMissionFormSheet(context, mc)),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('New'),
                    ),
                  ),
                  if (mc.missions.isEmpty)
                    Text('No missions yet. Ask the AI below or create one with “New”.', style: Theme.of(context).textTheme.bodySmall),
                  for (final m in [...mc.missions.where((m) => m.isOpen), ...mc.missions.where((m) => !m.isOpen).take(2)])
                    Padding(
                      padding: const EdgeInsets.only(bottom: Space.md),
                      child: MissionCard(mission: m, onAction: (a) async => _snack(await mc.transition(m.id, a))),
                    ),
                  const SectionHeader('Ask the charging agent'),
                  _Chat(mc: mc, input: _input, onSend: _send),
                  const SectionHeader('Fault diagnosis'),
                  DiagnosisPanel(diagnosis: mc.diagnosis, onRun: () async => _snack(await mc.runDiagnosis())),
                  const SectionHeader('Audit history'),
                  AuditPanel(entries: mc.audit, onLoad: () async => _snack(await mc.loadAudit())),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.mc});
  final MissionControlState mc;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (label, color) = !mc.paired
        ? ('NOT PAIRED', p.neutral)
        : mc.lastRefresh == null
            ? ('CONNECTING', p.accent)
            : mc.aiAvailable
                ? ('AI ONLINE', p.positive)
                : ('AI OFFLINE', p.warning);
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.sm),
            gradient: LinearGradient(colors: [p.accent.withValues(alpha: 0.25), p.positive.withValues(alpha: 0.18)]),
            border: Border.all(color: p.accent.withValues(alpha: 0.4)),
          ),
          child: Icon(Icons.auto_awesome_rounded, color: p.accent, size: 20),
        ),
        const SizedBox(width: Space.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Mission Control', style: Theme.of(context).textTheme.titleMedium),
              Text('AI charging agent · plans, simulations, diagnosis', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        DataBadge(label, color: color),
        if (mc.paired)
          IconButton(
            tooltip: 'Refresh',
            onPressed: mc.loading ? null : mc.refresh,
            icon: mc.loading
                ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.textSecondary))
                : const Icon(Icons.refresh_rounded),
          ),
      ],
    );
  }
}

class _NotPaired extends StatelessWidget {
  const _NotPaired();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.cloud_outlined, color: p.accent),
            const SizedBox(width: Space.sm),
            Text('Internet pairing required', style: Theme.of(context).textTheme.titleSmall),
          ]),
          const SizedBox(height: Space.sm),
          Text(
            'Mission Control runs on the SmartCharge cloud backend, which reads the telemetry your wallbox uploads. '
            'Pair this app with your wallbox (one-time code on the wallbox screen) to use missions, the Digital Twin, '
            'diagnosis and the AI agent. Local charging and RFID work without it.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: Space.md),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ConnectionScreen())),
            icon: const Icon(Icons.link_rounded),
            label: const Text('Open connection settings'),
          ),
        ],
      ),
    );
  }
}

class _LiveCard extends StatelessWidget {
  const _LiveCard({required this.mc});
  final MissionControlState mc;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = mc.telemetry;
    return AppCard(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('WALLBOX DATA (AS SEEN BY THE BACKEND)', style: AppType.overline(p).copyWith(fontSize: 9)),
                const SizedBox(height: 6),
                Text(t?.state?.replaceAll('_', ' ') ?? 'Unknown', style: AppType.valueSmall(p).copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  t?.ageMs == null ? 'No telemetry received' : 'Updated ${(t!.ageMs! / 1000).round()} s ago',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              DataBadge.wire(t?.freshness ?? 'UNKNOWN', p),
              const SizedBox(height: 6),
              DataBadge.wire(t?.provenance ?? 'UNKNOWN', p),
            ],
          ),
        ],
      ),
    );
  }
}

class _Chat extends StatelessWidget {
  const _Chat({required this.mc, required this.input, required this.onSend});

  final MissionControlState mc;
  final TextEditingController input;
  final Future<void> Function([String?]) onSend;

  static const _prompts = [
    'Prepare the car for departure at 07:00 and reach 80 %.',
    'Estimate when charging will be complete.',
    'How much will this session cost?',
    'Explain why charging stopped and what to do next.',
  ];

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final enabled = mc.aiAvailable && !mc.asking;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!mc.aiAvailable && mc.lastRefresh != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.sm),
            child: NoticeCard(
              icon: Icons.info_outline_rounded,
              color: p.neutral,
              text: 'AI offline — the backend has no AI key or no internet. Missions, simulations and diagnosis above still work; '
                  'the Assistant tab answers with the Offline AI (marked "Offline AI").',
            ),
          ),
        for (final e in mc.chat) ChatBubble(entry: e),
        if (mc.asking)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Row(children: [
              SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
              const SizedBox(width: Space.sm),
              Text('Agent is checking live data and running tools…', style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        if (mc.chat.isEmpty)
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final q in _prompts)
                ActionChip(label: Text(q, style: const TextStyle(fontSize: 12)), onPressed: enabled ? () => onSend(q) : null),
            ],
          ),
        const SizedBox(height: Space.sm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: input,
                enabled: enabled,
                minLines: 1,
                maxLines: 4,
                maxLength: 2000,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => onSend(),
                decoration: InputDecoration(
                  hintText: mc.aiAvailable ? 'Describe a charging goal or ask a question…' : 'AI offline',
                  counterText: '',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md)),
                ),
              ),
            ),
            const SizedBox(width: Space.sm),
            IconButton.filled(onPressed: enabled ? () => onSend() : null, icon: const Icon(Icons.send_rounded), tooltip: 'Send'),
          ],
        ),
        const SizedBox(height: Space.xs),
        Text(
          'The agent reads live data and runs simulations. It cannot start charging (RFID only) and every stop/pause/resume '
          'needs your approval above.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
        ),
      ],
    );
  }
}

/// Inline notice with an icon (errors, unavailable features).
class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.palette.textPrimary))),
        ],
      ),
    );
  }
}

String fmtWhen(DateTime? t) {
  if (t == null) return '—';
  final now = DateTime.now();
  final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
  return sameDay ? Fmt.time(t) : '${Fmt.date(t)} ${Fmt.time(t)}';
}
