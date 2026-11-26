import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../ai/ai_answer.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../state/planner.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/twin/component_sheet.dart';

const _sim = Color(0xFFB98BFF);
const _aiBlue = Color(0xFF7FB7FF);

String scenarioName(String id) => switch (id) {
      'NOW' => 'Start now',
      'LATER' => 'Start later',
      'WINDOW' => 'Time window',
      'CHEAPEST' => 'Cheapest hours',
      'REDUCED_TARGET' => 'Reduced target',
      _ => id,
    };

String _when(DateTime? t) {
  if (t == null) return '—';
  final n = DateTime.now();
  final today = t.year == n.year && t.month == n.month && t.day == n.day;
  return today ? Fmt.time(t) : '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} ${Fmt.time(t)}';
}

String _dur(double? minutes) {
  if (minutes == null) return '—';
  final m = minutes.round();
  return m >= 60 ? '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m' : '${m}m';
}

/// Source tag for a goal input.
DataBadge sourceBadge(GoalField f, AppPalette p) {
  final (label, color) = switch (f.source) {
    'USER' => ('YOUR INPUT', p.textSecondary),
    'PROFILE' => ('PROFILE', p.textSecondary),
    'MEASURED' => (f.quality ?? 'MEASURED', f.quality == 'LIVE' ? p.positive : (f.quality == 'SIMULATED' ? _sim : p.warning)),
    'HISTORY' => ('HISTORY', p.accent),
    'ASSUMED' => ('ASSUMED', p.warning),
    'NONE' => ('NONE', p.neutral),
    _ => ('MISSING', p.critical),
  };
  return DataBadge(label, color: color);
}

/// Conversational goal-based planner. The AI turns words into a goal; the
/// Digital Twin on the backend computes every number; you approve.
class PlannerView extends StatefulWidget {
  const PlannerView({super.key, this.onOpenLab, this.onRun});

  /// Switches the Twin screen to the Live view (run the plan on the virtual wallbox).
  final VoidCallback? onRun;

  /// Switches the Twin screen to the Lab after the goal was copied there.
  final VoidCallback? onOpenLab;

  @override
  State<PlannerView> createState() => _PlannerViewState();
}

class _PlannerViewState extends State<PlannerView> {
  final _input = TextEditingController();

  static const _examples = [
    'I want my car to reach 80% battery charge before 7:00 AM.',
    'How much will charging cost tonight?',
    'Compare charging now versus starting at 23:00.',
    'Can I reach 80% before my departure?',
    'أريد أن تصل البطارية إلى ٨٠٪ قبل الساعة ٧ صباحًا',
  ];

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _send([String? text]) async {
    final t = text ?? _input.text;
    if (t.trim().isEmpty) return;
    _input.clear();
    FocusScope.of(context).unfocus();
    await context.planner.send(t);
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.planner;
    return ListenableBuilder(
      listenable: pl,
      builder: (context, _) {
        final p = context.palette;
        final side = ((MediaQuery.sizeOf(context).width - 600) / 2).clamp(Space.gutter, double.infinity);
        return ListView(
          padding: EdgeInsets.fromLTRB(side, Space.sm, side, Space.huge),
          children: [
            Row(children: [
              Expanded(
                child: Wrap(spacing: Space.sm, runSpacing: 4, children: [
                  DataBadge('SIMULATION ONLY', color: _sim, tooltip: context.trs('Plans are computed by the Digital Twin; nothing is sent to the wallbox')),
                  DataBadge(
                    pl.offline || !pl.paired ? 'OFFLINE AI - VALIDATED LOCALLY' : switch (pl.aiStatus) { 'unavailable' => 'AI OFF', 'failed' => 'AI ERROR', _ => 'GEMINI ASSIST' },
                    color: pl.offline || !pl.paired ? const Color(0xFF34C3A0) : (pl.aiStatus == 'failed' ? p.warning : _aiBlue),
                  ),
                ]),
              ),
              if (pl.turns.isNotEmpty)
                IconButton(tooltip: context.trs('New goal'), onPressed: pl.reset, icon: const Icon(Icons.restart_alt_rounded, size: 20)),
            ]),
            const SizedBox(height: Space.sm),
            if (!pl.paired && pl.turns.isEmpty) const _OfflineCard(),
            if (pl.turns.isEmpty) ...[
              Text(context.trs('Describe your charging goal. The assistant asks for anything missing, the Digital Twin computes the plans, and you approve.'),
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: Space.sm),
              Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
                for (final e in _examples)
                  ActionChip(label: Text(e, style: const TextStyle(fontSize: 12)), onPressed: pl.busy ? null : () => _send(e)),
              ]),
            ],
            for (final t in pl.turns) _Turn(turn: t),
            if (pl.busy)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.sm),
                child: Row(children: [
                  SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
                  const SizedBox(width: Space.sm),
                  Text(context.trs('Understanding the goal and running the Digital Twin…'), style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            const SizedBox(height: Space.sm),
            _InputBar(controller: _input, enabled: !pl.busy, onSend: _send, onManual: () => showGoalSheet(context, pl)),
            if (pl.hasGoal) ...[
              SectionHeader('Charging goal', trailing: TextButton(onPressed: () => showGoalSheet(context, pl), child: Text(context.trs('Revise')))),
              _GoalSummary(planner: pl),
            ],
            if (pl.plan != null) ...[
              SectionHeader('Scenarios', trailing: const DataBadge('DIGITAL TWIN', color: _sim)),
              _PlanSection(planner: pl, onOpenLab: widget.onOpenLab),
              const SizedBox(height: Space.sm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  key: const Key('planner-run-in-simulation'),
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFF7A3FF2)),
                  onPressed: pl.runPlanFor() != null && context.twinRun.available
                      ? () {
                          context.twinRun.prepare(pl.runPlanFor()!);
                          widget.onRun?.call();
                        }
                      : null,
                  icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                  label: Text(context.trs('Run in Simulation')),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Shown when the planner works on the phone (not paired / offline).
class _OfflineCard extends StatelessWidget {
  const _OfflineCard();

  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.all(Space.md),
        child: Text(
          context.trs('Offline AI: your goal is understood and planned on this phone with the same Digital Twin model (validated locally). Pair the app to use Gemini and backend validation.'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
}

class _InputBar extends StatelessWidget {
  const _InputBar({required this.controller, required this.enabled, required this.onSend, required this.onManual});
  final TextEditingController controller;
  final bool enabled;
  final Future<void> Function([String?]) onSend;
  final VoidCallback onManual;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      IconButton(tooltip: context.trs('Enter the goal manually'), onPressed: enabled ? onManual : null, icon: const Icon(Icons.tune_rounded)),
      Expanded(
        child: TextField(
          controller: controller,
          enabled: enabled,
          minLines: 1,
          maxLines: 4,
          maxLength: 2000,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => onSend(),
          decoration: InputDecoration(
            hintText: 'e.g. 80% before 7:00 AM · ٨٠٪ قبل ٧ صباحًا',
            counterText: '',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md)),
          ),
        ),
      ),
      const SizedBox(width: Space.sm),
      IconButton.filled(onPressed: enabled ? () => onSend() : null, icon: const Icon(Icons.send_rounded), tooltip: context.trs('Send')),
    ]);
  }
}

class _Turn extends StatelessWidget {
  const _Turn({required this.turn});
  final PlannerTurn turn;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final pl = context.planner;
    if (turn.role == TurnRole.user) {
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Container(
          margin: const EdgeInsets.only(bottom: Space.sm, left: 40),
          padding: const EdgeInsets.all(Space.md),
          decoration: BoxDecoration(color: p.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(Radii.md)),
          child: Text(turn.text, style: t.bodyMedium),
        ),
      );
    }
    final color = turn.kind == TurnKind.error ? p.warning : p.border;
    return Container(
      margin: const EdgeInsets.only(bottom: Space.sm, right: 24),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: color)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (turn.kind == TurnKind.error) ...[
          Text(turn.text, style: t.bodyMedium),
          const SizedBox(height: 6),
          TextButton.icon(onPressed: () => showGoalSheet(context, pl), icon: const Icon(Icons.tune_rounded, size: 18), label: Text(context.trs('Enter the goal manually'))),
        ],
        for (final m in turn.invalid) Text(m, style: t.bodySmall?.copyWith(color: p.critical)),
        if (turn.kind == TurnKind.questions)
          for (final q in turn.questions) _QuestionRow(question: q, active: pl.questions.any((x) => x.field == q.field)),
        if (turn.kind == TurnKind.plan) ...[
          Row(children: [
            if (pl.explanationSource == 'OFFLINE_AI')
              const AiSourceBadge(source: AiSource.offline)
            else if (pl.explanationSource == 'AI')
              const AiSourceBadge(source: AiSource.gemini)
            else
              DataBadge('COMPUTED SUMMARY', color: p.accent),
          ]),
          const SizedBox(height: 6),
          SelectableText(turn.text, style: t.bodyMedium),
        ],
      ]),
    );
  }
}

/// A follow-up question with an inline way to answer it (no AI needed).
class _QuestionRow extends StatefulWidget {
  const _QuestionRow({required this.question, required this.active});
  final PlannerQuestion question;
  final bool active;

  @override
  State<_QuestionRow> createState() => _QuestionRowState();
}

class _QuestionRowState extends State<_QuestionRow> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  static const _numeric = {'currentSocPct': '%', 'targetSocPct': '%', 'batteryCapacityKwh': 'kWh', 'chargingPowerKw': 'kW', 'efficiencyPct': '%'};

  Future<void> _pickDeparture(String day) async {
    final r = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 7, minute: 0),
      builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!),
    );
    if (r == null || !mounted) return;
    final hhmm = '${r.hour.toString().padLeft(2, '0')}:${r.minute.toString().padLeft(2, '0')}';
    await context.planner.patch({'departureLocal': hhmm, 'departureDay': day}, echo: 'Departure $hhmm${day == 'unspecified' ? '' : ' $day'}');
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question;
    final t = Theme.of(context).textTheme;
    final pl = context.planner;
    final unit = _numeric[q.field];
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(q.question, style: t.bodyMedium),
        if (widget.active) ...[
          const SizedBox(height: 6),
          if (unit != null)
            Row(children: [
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _c,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(isDense: true, suffixText: unit, border: const OutlineInputBorder()),
                  onSubmitted: (_) => _submit(pl, unit),
                ),
              ),
              const SizedBox(width: Space.sm),
              FilledButton.tonal(onPressed: pl.busy ? null : () => _submit(pl, unit), child: Text(context.trs('Answer'))),
              if (q.suggestion != null) ...[
                const SizedBox(width: Space.sm),
                TextButton(
                  onPressed: pl.busy ? null : () => pl.patch({q.field: q.suggestion}, echo: '${q.suggestion} $unit'),
                  child: Text('Use ${q.suggestion}'),
                ),
              ],
            ])
          else if (q.field.startsWith('departure'))
            Wrap(spacing: Space.sm, runSpacing: 4, children: [
              if (q.field == 'departure_day') ...[
                OutlinedButton(onPressed: () => _pickDeparture('today'), child: Text(context.trs('Today…'))),
                OutlinedButton(onPressed: () => _pickDeparture('tomorrow'), child: Text(context.trs('Tomorrow…'))),
              ] else
                OutlinedButton.icon(onPressed: () => _pickDeparture('unspecified'), icon: const Icon(Icons.schedule_rounded, size: 18), label: Text(context.trs('Pick time'))),
              if (q.field == 'departure') TextButton(onPressed: () => pl.patch({'noDeadline': true}, echo: 'No deadline'), child: Text(context.trs('No deadline'))),
            ]),
        ],
      ]),
    );
  }

  void _submit(PlannerState pl, String unit) {
    final v = double.tryParse(_c.text.replaceAll(',', '.'));
    if (v == null) return;
    pl.patch({widget.question.field: v}, echo: '${_c.text} $unit');
  }
}

class _GoalSummary extends StatelessWidget {
  const _GoalSummary({required this.planner});
  final PlannerState planner;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final i = planner.inputs;
    String v(String k, String unit, int d) => i[k]?.value == null ? '—' : '${i[k]!.value!.toStringAsFixed(d)} $unit';
    final dep = i['departure'];
    final rows = <(String, String, GoalField?)>[
      ('Current battery', v('currentSocPct', '%', 0), i['currentSocPct']),
      ('Target battery', v('targetSocPct', '%', 0), i['targetSocPct']),
      ('Battery capacity', v('batteryCapacityKwh', 'kWh', 1), i['batteryCapacityKwh']),
      ('Charging power', v('chargingPowerKw', 'kW', 2), i['chargingPowerKw']),
      ('Efficiency', v('efficiencyPct', '%', 0), i['efficiencyPct']),
      ('Departure', dep?.value == null ? (dep?.source == 'NONE' ? 'No deadline' : '—') : _when(DateTime.fromMillisecondsSinceEpoch(dep!.value!.round())), dep),
      ('Tariff', i['tariff']?.source == 'PROFILE' ? 'From your profile' : 'Not configured', i['tariff']),
    ];
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final r in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              Expanded(child: Text(r.$1, style: t.bodyMedium?.copyWith(color: p.textSecondary))),
              Text(r.$2, style: AppType.mono(p).copyWith(fontSize: 13, color: p.textPrimary)),
              if (r.$3 != null) ...[const SizedBox(width: Space.sm), sourceBadge(r.$3!, p)],
            ]),
          ),
        if (planner.goal['windowStartLocal'] != null)
          Text('Window ${planner.goal['windowStartLocal']}–${planner.goal['windowEndLocal']}', style: t.bodySmall),
        if (planner.goal['laterStartLocal'] != null) Text('Compare a start at ${planner.goal['laterStartLocal']}', style: t.bodySmall),
        const SizedBox(height: 6),
        for (final n in planner.notes) Text('• $n', style: t.bodySmall?.copyWith(fontSize: 11)),
      ]),
    );
  }
}

class _PlanSection extends StatelessWidget {
  const _PlanSection({required this.planner, this.onOpenLab});
  final PlannerState planner;
  final VoidCallback? onOpenLab;

  Future<void> _approve(BuildContext context) async {
    final s = planner.selected!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Approve “${scenarioName(s.id)}”?'),
        content: Text(
          'Mission Control will monitor this plan (target ${s.targetSocPct?.toStringAsFixed(0)} %, done ~${_when(s.completion)}). '
          'The backend recomputes it first. Nothing is sent to the wallbox: charging starts only when you tap your RFID card.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(context.trs('Approve plan'))),
        ],
      ),
    );
    if (ok == true) await planner.approve();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final plan = planner.plan!;
    final sel = planner.selected;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(
          color: (plan.targetFeasible ? p.positive : p.warning).withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: (plan.targetFeasible ? p.positive : p.warning).withValues(alpha: 0.4)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            plan.targetFeasible
                ? '${plan.targetSocPct?.toStringAsFixed(0)} % is reachable${plan.deadline != null ? ' before ${_when(plan.deadline)}' : ''}'
                : '${plan.targetSocPct?.toStringAsFixed(0)} % is not reachable before ${_when(plan.deadline)}',
            style: t.titleSmall,
          ),
          const SizedBox(height: 3),
          Text(
            'Needs ${plan.energyAtWallWh == null ? '—' : Fmt.kwh(plan.energyAtWallWh!, digits: 1)} from the wallbox '
            '(${plan.batteryEnergyKwh?.toStringAsFixed(1) ?? '—'} kWh into the battery). ${plan.objective}',
            style: t.bodySmall,
          ),
        ]),
      ),
      const SizedBox(height: Space.sm),
      for (final s in plan.scenarios)
        _ScenarioCard(scenario: s, selected: planner.selectedId == s.id, recommended: plan.recommendedId == s.id, onTap: () => planner.select(s.id)),
      if (plan.alternatives.isNotEmpty) ...[
        const SizedBox(height: Space.sm),
        AppCard(
          padding: const EdgeInsets.all(Space.md),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.trs('Alternatives'), style: t.titleSmall),
            for (final a in plan.alternatives) Text('• ${_alt(a)}', style: t.bodySmall),
          ]),
        ),
      ],
      const SizedBox(height: Space.sm),
      Text(plan.tariffNote, style: t.bodySmall?.copyWith(fontSize: 11)),
      Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            dense: true,
            title: Text(context.trs('Assumptions & data quality'), style: t.bodySmall?.copyWith(color: p.accent)),
            children: [for (final a in plan.assumptions) Align(alignment: AlignmentDirectional.centerStart, child: Text('• $a', style: t.bodySmall))],
          ),
        ),
      ),
      if (planner.approvalMessage != null)
        Padding(padding: const EdgeInsets.only(bottom: Space.sm), child: Text(planner.approvalMessage!, style: t.bodySmall?.copyWith(color: p.textPrimary))),
      Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
        FilledButton.icon(
          onPressed: sel != null && sel.feasible && !planner.approving ? () => _approve(context) : null,
          icon: planner.approving ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.task_alt_rounded, size: 18),
          label: Text(sel == null ? 'Select a scenario' : (sel.feasible ? 'Approve plan' : 'Not feasible')),
        ),
        OutlinedButton.icon(onPressed: () => showGoalSheet(context, planner), icon: const Icon(Icons.edit_outlined, size: 18), label: Text(context.trs('Revise goal'))),
        if (onOpenLab != null)
          TextButton.icon(
            onPressed: () {
              planner.openInLab(context.twinLab);
              onOpenLab!();
            },
            icon: const Icon(Icons.science_outlined, size: 18),
            label: Text(context.trs('Open in Lab')),
          ),
      ]),
    ]);
  }

  static String _alt(Map<String, dynamic> a) => switch (a['kind']) {
        'REDUCE_TARGET' => 'Lower the target to ${(a['targetSocPct'] as num).round()} % — reachable before departure.',
        'EXTEND_DEPARTURE' => 'Leave at ${_when(DateTime.fromMillisecondsSinceEpoch((a['departureMs'] as num).round()))} or later to reach the full target.',
        'START_EARLIER' => a['inPast'] == true
            ? 'Starting earlier would have needed ${_when(DateTime.fromMillisecondsSinceEpoch((a['requiredStartMs'] as num).round()))} — already passed.'
            : 'Start by ${_when(DateTime.fromMillisecondsSinceEpoch((a['requiredStartMs'] as num).round()))}.',
        'HIGHER_POWER' => 'It would need about ${a['requiredPowerKw']} kW — only if your car and this wallbox support it.',
        _ => '${a['kind']}',
      };
}

class _ScenarioCard extends StatelessWidget {
  const _ScenarioCard({required this.scenario, required this.selected, required this.recommended, required this.onTap});
  final PlanScenario scenario;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final s = scenario;
    final tone = s.feasible ? p.positive : p.critical;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Semantics(
        selected: selected,
        button: true,
        label: '${scenarioName(s.id)} scenario',
        child: AnimatedContainer(
          duration: Motion.base,
          decoration: BoxDecoration(
            color: selected ? p.accent.withValues(alpha: 0.07) : p.surface,
            borderRadius: BorderRadius.circular(Radii.md),
            border: Border.all(color: selected ? Color.lerp(p.accent, p.positive, 0.5)! : p.border, width: selected ? 1.5 : 1),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.md),
              onTap: onTap,
              onLongPress: () => _details(context),
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(scenarioName(s.id), style: t.titleSmall)),
                    if (recommended) ...[DataBadge('RECOMMENDED', color: p.accent), const SizedBox(width: 6)],
                    DataBadge(s.feasible ? 'FEASIBLE' : 'NOT FEASIBLE', color: tone),
                  ]),
                  const SizedBox(height: 6),
                  Wrap(spacing: Space.md, runSpacing: 2, children: [
                    _kv(context, 'Start', _when(s.start)),
                    _kv(context, 'Done', s.completion == null ? '—' : _when(s.completion)),
                    _kv(context, 'Target', '${s.targetSocPct?.toStringAsFixed(0) ?? '—'} %'),
                    _kv(context, 'Energy', s.energyWh == null ? '—' : Fmt.kwh(s.energyWh!, digits: 1)),
                    _kv(context, 'Charging', _dur(s.chargingMinutes)),
                    _kv(context, 'Cost', s.cost == null ? '—' : '≈${s.cost!.toStringAsFixed(2)} ${s.currency}'),
                  ]),
                  if (!s.feasible && s.reason != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(s.violations.isNotEmpty ? s.violations.first : _reason(s.reason!), style: t.bodySmall?.copyWith(color: p.critical)),
                    ),
                  if (s.feasible && !s.worstCaseFeasible)
                    Text(context.trs('Tight: at the low end of the power estimate it would finish late.'), style: t.bodySmall?.copyWith(color: p.warning)),
                  if (s.basis == 'LATEST_START_THAT_MEETS_DEPARTURE')
                    Text(context.trs('Latest start that still meets the departure.'), style: t.bodySmall?.copyWith(fontSize: 11)),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(onPressed: () => _details(context), child: Text(context.trs('Details'))),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _reason(String r) => switch (r) {
        'TARGET_NOT_REACHED_BEFORE_DEADLINE' => 'Does not reach the target before departure.',
        'NO_TARGET' => 'Target is not above the current battery %.',
        'NO_TIME_OF_USE_TARIFF' => 'Needs a time-of-use tariff.',
        _ => r,
      };

  Widget _kv(BuildContext context, String k, String v) {
    final p = context.palette;
    return Text.rich(TextSpan(children: [
      TextSpan(text: '$k ', style: TextStyle(fontSize: 11, color: p.textTertiary)),
      TextSpan(text: v, style: AppType.mono(p).copyWith(fontSize: 12, color: p.textPrimary)),
    ]));
  }

  void _details(BuildContext context) {
    final s = scenario;
    showComponentSheet(context, icon: Icons.insights_rounded, title: scenarioName(s.id), subtitle: context.trs('Digital Twin simulation — not a measurement'), rows: [
      DetailRow('Feasible', s.feasible ? 'Yes' : 'No', quality: context.trs('SIMULATED')),
      DetailRow('Start', _when(s.start), quality: context.trs('SIMULATED')),
      DetailRow('Completion', _when(s.completion), quality: context.trs('SIMULATED')),
      DetailRow('Completion band', s.earliest == null ? '—' : '${_when(s.earliest)} – ${_when(s.latest)}', quality: 'COMPUTED'),
      DetailRow('Charging time', _dur(s.chargingMinutes), quality: context.trs('SIMULATED')),
      DetailRow('Energy at the wall', s.energyWh == null ? '—' : Fmt.kwh(s.energyWh!, digits: 2), quality: 'COMPUTED'),
      DetailRow('Estimated cost', s.cost == null ? '—' : '${s.cost!.toStringAsFixed(2)} ${s.currency}', quality: 'ESTIMATED'),
      DetailRow('Target', '${s.targetSocPct?.toStringAsFixed(0) ?? '—'} %', quality: 'YOUR INPUT'),
    ], footnote: [...s.violations, ...s.warnings, ...s.assumptions].join('\n'));
  }
}

/// Manual goal entry / revision (works without the AI).
Future<void> showGoalSheet(BuildContext context, PlannerState pl) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _GoalSheet(planner: pl),
  );
}

class _GoalSheet extends StatefulWidget {
  const _GoalSheet({required this.planner});
  final PlannerState planner;

  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  late final Map<String, TextEditingController> _c = {
    for (final k in ['currentSocPct', 'targetSocPct', 'batteryCapacityKwh', 'chargingPowerKw', 'efficiencyPct'])
      k: TextEditingController(text: (widget.planner.goal[k] as num?)?.toString() ?? ''),
  };
  TimeOfDay? _departure;
  String _day = 'unspecified';
  bool _noDeadline = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _noDeadline = widget.planner.goal['noDeadline'] == true;
    final dep = widget.planner.goal['departureAtMs'];
    if (dep is num) {
      final t = DateTime.fromMillisecondsSinceEpoch(dep.toInt());
      _departure = TimeOfDay(hour: t.hour, minute: t.minute);
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  static const _labels = {
    'currentSocPct': ('Current battery (from the car)', '%'),
    'targetSocPct': ('Target battery', '%'),
    'batteryCapacityKwh': ('Usable capacity', 'kWh'),
    'chargingPowerKw': ('Charging power (optional — measured if empty)', 'kW'),
    'efficiencyPct': ('Charging efficiency (optional)', '%'),
  };

  void _submit() {
    final patch = <String, dynamic>{};
    final clear = <String>[];
    for (final e in _c.entries) {
      final txt = e.value.text.trim().replaceAll(',', '.');
      if (txt.isEmpty) {
        if (e.key == 'chargingPowerKw' || e.key == 'efficiencyPct') clear.add(e.key);
        continue;
      }
      final v = double.tryParse(txt);
      if (v == null) return setState(() => _error = 'Invalid number for ${_labels[e.key]!.$1}.');
      patch[e.key] = v;
    }
    if (_noDeadline) {
      patch['noDeadline'] = true;
    } else if (_departure != null) {
      patch['departureLocal'] = '${_departure!.hour.toString().padLeft(2, '0')}:${_departure!.minute.toString().padLeft(2, '0')}';
      patch['departureDay'] = _day;
    }
    if (clear.isNotEmpty) patch['clear'] = clear;
    Navigator.pop(context);
    widget.planner.patch(patch, echo: 'Updated the goal manually');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, MediaQuery.viewInsetsOf(context).bottom + Space.xxl),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.trs('Charging goal'), style: t.titleMedium),
          Text(context.trs('Values you type are labelled YOUR INPUT. The backend validates them and the Digital Twin computes the plans.'), style: t.bodySmall),
          for (final e in _c.entries)
            TextField(
              controller: e.value,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: _labels[e.key]!.$1, suffixText: _labels[e.key]!.$2),
            ),
          SizedBox(height: Space.md),
          Row(children: [
            Expanded(child: Text(context.trs('Departure'), style: t.labelLarge)),
            TextButton(
              onPressed: _noDeadline
                  ? null
                  : () async {
                      final r = await showTimePicker(
                        context: context,
                        initialTime: _departure ?? TimeOfDay(hour: 7, minute: 0),
                        builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!),
                      );
                      if (r != null) setState(() => _departure = r);
                    },
              child: Text(_departure == null ? 'Pick time' : _departure!.format(context)),
            ),
          ]),
          if (_departure != null && !_noDeadline)
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'unspecified', label: Text(context.trs('Next'))),
                ButtonSegment(value: 'today', label: Text(context.trs('Today'))),
                ButtonSegment(value: 'tomorrow', label: Text(context.trs('Tomorrow'))),
              ],
              selected: {_day},
              onSelectionChanged: (s) => setState(() => _day = s.first),
            ),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: Text(context.trs('No departure deadline')), value: _noDeadline, onChanged: (v) => setState(() => _noDeadline = v)),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: Space.md),
          FilledButton(onPressed: _submit, child: Text(context.trs('Validate & simulate'))),
        ]),
      ),
    );
  }
}
