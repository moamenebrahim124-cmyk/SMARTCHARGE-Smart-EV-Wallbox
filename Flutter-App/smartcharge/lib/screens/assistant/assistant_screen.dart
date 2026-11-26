import 'package:flutter/material.dart';

import '../../assistant/assistant_controller.dart';
import '../../assistant/assistant_intent.dart';
import '../../assistant/assistant_text.dart';
import '../../assistant/charging_planner.dart';
import '../../assistant/goal.dart';
import '../../comparison/comparison_view.dart';
import '../../comparison/twin_sim_comparison.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../l10n/l10n.dart';
import '../../core/theme/tokens.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/surfaces.dart';
import '../simulator/simulation_banner.dart';

// AI charging assistant (Run 2). The chat turns goals into structured
// requests; every number on this screen comes from the Digital Twin
// (PlanResult) or the Simulator — nothing is computed here. Approval is an
// explicit button on the confirmation screen; execution is virtual only.
// This screen never sees the wallbox state controller or a physical service
// (test/assistant_isolation_test.dart).

TextDirection _dir(String lang) => lang == 'ar' ? TextDirection.rtl : TextDirection.ltr;

/// Small uppercase tag: SIMULATED / ≈ Approx. / feasibility.
class AssistantTag extends StatelessWidget {
  const AssistantTag(this.text, this.color, {super.key});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: color.withValues(alpha: 0.5), width: 0.8),
        ),
        child: Text(text, style: TextStyle(color: color, fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
      );
}

class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, required this.controller});
  final AssistantController controller;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  AssistantController get c => widget.controller;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _input.text;
    if (t.trim().isEmpty) return;
    _input.clear();
    await c.send(t);
    _toEnd();
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: Motion.fast, curve: Motion.standard);
      });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      body: Column(children: [
        const SimulationModeBanner(),
        Expanded(
          child: AnimatedBuilder(
            animation: c,
            builder: (context, _) => SafeArea(
              top: false,
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.sm, Space.xs, Space.sm, 0),
                  child: Row(children: [
                    IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back_rounded)),
                    Expanded(child: Text(context.trs('Charging assistant'), style: Theme.of(context).textTheme.titleLarge)),
                    IconButton(
                      key: const Key('assistant-form'),
                      tooltip: context.trs('Manual goal form'),
                      onPressed: () => showManualGoalForm(context, c),
                      icon: const Icon(Icons.edit_note_rounded),
                    ),
                    IconButton(tooltip: context.trs('New conversation'), onPressed: c.reset, icon: const Icon(Icons.restart_alt_rounded)),
                  ]),
                ),
                if (c.aiUnavailable)
                  _Notice(
                    key: const Key('assistant-ai-notice'),
                    text: aiNotice(c.aiFailure ?? 'AI_UNAVAILABLE', c.lang),
                    lang: c.lang,
                    onForm: () => showManualGoalForm(context, c),
                  ),
                if (!c.simulatorAvailable)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.gutter, vertical: Space.xs),
                    child: Text(context.trs('Plans can be computed, but they run only in Simulator mode (Settings → Connection).'),
                        style: TextStyle(color: p.warning, fontSize: 12)),
                  ),
                Expanded(
                  child: ListView(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.lg),
                    children: [
                      if (c.turns.isEmpty) _Intro(),
                      if (c.turns.isEmpty || (!c.busy && c.turns.last.role == TurnRole.assistant && c.result == null))
                        _Suggestions(lang: c.turns.isEmpty ? (context.lang == AppLanguage.ar ? 'ar' : 'en') : c.lang, onTap: (q) async {
                          await c.send(q);
                          _toEnd();
                        }),
                      for (final t in c.turns) _TurnView(turn: t, controller: c),
                      if (c.busy)
                        const Padding(
                          key: Key('assistant-typing'),
                          padding: EdgeInsets.symmetric(vertical: Space.sm),
                          child: Align(alignment: AlignmentDirectional.centerStart, child: TypingIndicator()),
                        ),
                      if (c.result != null) _PlanSection(controller: c),
                      if (c.execution != null && c.simulator() != null) _ExecutionProgress(controller: c),
                    ],
                  ),
                ),
                _Composer(controller: _input, busy: c.busy, onSend: _send),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Intro extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(context.trs('Tell me a charging goal — English or Arabic.'), style: t.titleSmall),
        const SizedBox(height: Space.xs),
        Text('e.g. "From 40 % to 80 %, 60 kWh battery, ready by 7 AM" · «عايز العربية تبقى 80% قبل 7 الصبح»', style: t.bodySmall),
        const SizedBox(height: Space.sm),
        Text(
          'The AI only reads your request. The Digital Twin computes energy, time and cost; the box cannot read the battery '
          'or change the current. Approved plans run in the Simulator only.',
          style: t.bodySmall,
        ),
      ]),
    );
  }
}

/// Suggestion chips (Arabic / English) — one tap sends the question.
class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.lang, required this.onTap});
  final String lang;
  final ValueChanged<String> onTap;

  static const ar = [
    'عايز العربية تكون جاهزة الساعة 7 الصبح',
    'إيه هي شريحة 650؟',
    'لو شحنت على 20 أمبير؟',
    'إيه اللي النظام مايقدرش يعمله؟',
  ];
  static const en = [
    '80% by 7 am, 40 kWh battery, now at 30%',
    'What is the 650 kWh cliff?',
    'What if I charge at 20 A?',
    'What can the system not do?',
  ];

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: _dir(lang),
        child: Padding(
          padding: const EdgeInsets.only(top: Space.sm, bottom: Space.sm),
          child: Wrap(spacing: Space.sm, runSpacing: Space.xs, children: [
            for (final q in lang == 'ar' ? ar : en)
              ActionChip(label: Text(q, style: const TextStyle(fontSize: 12)), onPressed: () => onTap(q)),
          ]),
        ),
      );
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.text, required this.lang, required this.onForm});
  final String text;
  final String lang;
  final VoidCallback onForm;
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.gutter, vertical: Space.xs),
      child: Container(
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(color: p.warning.withValues(alpha: 0.10), borderRadius: Radii.control, border: Border.all(color: p.warning.withValues(alpha: 0.4))),
        child: Directionality(
          textDirection: _dir(lang),
          child: Row(children: [
            Icon(Icons.cloud_off_rounded, color: p.warning, size: 18),
            const SizedBox(width: Space.sm),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5))),
            TextButton(key: const Key('assistant-open-form'), onPressed: onForm, child: Text(lang == 'ar' ? 'النموذج' : 'Form')),
          ]),
        ),
      ),
    );
  }
}

class _TurnView extends StatelessWidget {
  const _TurnView({required this.turn, required this.controller});
  final AssistantTurn turn;
  final AssistantController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = turn.role == TurnRole.user;
    final color = switch (turn.kind) {
      _ when user => p.accent.withValues(alpha: 0.14),
      TurnKind.notice => p.warning.withValues(alpha: 0.10),
      TurnKind.execution => SimulationModeBanner.color.withValues(alpha: 0.12),
      _ => p.surfaceRaised,
    };
    final rtl = turn.lang == 'ar';
    return Directionality(
      textDirection: _dir(turn.lang),
      child: Align(
        alignment: user ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
        child: Container(
          margin: const EdgeInsets.only(bottom: Space.sm),
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(Space.md),
          decoration: BoxDecoration(color: color, borderRadius: Radii.control, border: Border.all(color: p.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!user && turn.source != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: AiSourceBadge(source: turn.source!)),
            if (!user && turn.source != null && identical(turn, controller.turns.last))
              RevealText(turn.text, style: TextStyle(fontSize: 13.5, height: 1.35, color: p.textPrimary))
            else
              Text(turn.text, style: TextStyle(fontSize: 13.5, height: 1.35, color: p.textPrimary)),
            if (turn.kind == TurnKind.notice && !user)
              TextButton.icon(
                key: const Key('assistant-retry'),
                onPressed: controller.busy ? null : controller.retryLast,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(rtl ? 'إعادة المحاولة' : 'Retry'),
              ),
            if (turn.timeOptions.isNotEmpty || turn.questions.contains(GoalField.deadline))
              Padding(
                padding: const EdgeInsets.only(top: Space.sm),
                child: Wrap(spacing: Space.sm, runSpacing: Space.xs, children: [
                  for (final t in turn.timeOptions)
                    ActionChip(label: Text(when(t, DateTime.now(), turn.lang)), onPressed: () => controller.chooseDeadline(t)),
                  if (turn.timeOptions.isEmpty)
                    ActionChip(
                      key: const Key('assistant-no-deadline'),
                      label: Text(rtl ? 'بدون موعد' : 'No deadline'),
                      onPressed: controller.chooseNoDeadline,
                    ),
                ]),
              ),
            if (turn.offerForm)
              TextButton.icon(
                onPressed: () => showManualGoalForm(context, controller),
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: Text(rtl ? 'نموذج الهدف اليدوي' : 'Manual goal form'),
              ),
            if (turn.kind == TurnKind.event && turn.event != null && controller.proposedEvent == turn.event)
              Padding(
                padding: const EdgeInsets.only(top: Space.sm),
                child: FilledButton.icon(
                  key: Key('assistant-run-event-${turn.event!.wire}'),
                  style: FilledButton.styleFrom(backgroundColor: SimulationModeBanner.color),
                  onPressed: controller.simulatorAvailable
                      ? () {
                          final a = controller.approveEventFromButton(turn.event!);
                          controller.runEvent(a);
                        }
                      : null,
                  icon: const Icon(Icons.science_rounded, size: 18),
                  label: Text(rtl ? 'تشغيل في المحاكي' : 'Run in Simulator'),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _PlanSection extends StatelessWidget {
  const _PlanSection({required this.controller});
  final AssistantController controller;

  @override
  Widget build(BuildContext context) {
    final r = controller.result!;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeader(controller.lang == 'ar' ? 'الخطط (محاكاة)' : 'Plans (simulated)', padding: const EdgeInsets.fromLTRB(4, Space.md, 4, Space.sm)),
      for (final o in r.options)
        PlanCard(
          option: o,
          result: r,
          lang: controller.lang,
          selected: controller.selectedId == o.id,
          recommended: r.recommendedId == o.id,
          onTap: () => controller.select(o.id),
          onReview: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => PlanConfirmationScreen(controller: controller, optionId: o.id),
          )),
        ),
    ]);
  }
}

/// One plan with its numbers, assumptions and badges.
class PlanCard extends StatelessWidget {
  const PlanCard({
    super.key,
    required this.option,
    required this.result,
    required this.lang,
    required this.selected,
    required this.recommended,
    required this.onTap,
    required this.onReview,
  });
  final PlanOption option;
  final PlanResult result;
  final String lang;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final o = option;
    final now = result.context.now;
    final ar = lang == 'ar';
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(k, style: TextStyle(fontSize: 12, color: p.textSecondary))),
            Text(v, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.textPrimary, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        );
    return Directionality(
      textDirection: _dir(lang),
      child: Padding(
        padding: const EdgeInsets.only(bottom: Space.sm),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: Key('plan-card-${o.id}'),
            borderRadius: Radii.card,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.all(Space.md),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: Radii.card,
                border: Border.all(color: selected ? p.accent : p.border, width: selected ? 1.6 : 1),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(planTitle(o, lang), style: Theme.of(context).textTheme.titleSmall)),
                  if (recommended) Padding(padding: const EdgeInsetsDirectional.only(end: 4), child: AssistantTag(ar ? 'مقترح' : 'SUGGESTED', p.positive)),
                  AssistantTag(o.feasible ? (ar ? 'ممكن' : 'FEASIBLE') : (ar ? 'غير ممكن' : 'INFEASIBLE'), o.feasible ? p.positive : p.critical),
                ]),
                const SizedBox(height: Space.xs),
                Wrap(spacing: 4, children: [AssistantTag(context.trs('SIMULATED'), SimulationModeBanner.color)]),
                const SizedBox(height: Space.sm),
                row(ar ? 'البدء' : 'Start', when(o.start, now, lang)),
                row(ar ? 'ضبط الشاحن (يدويًا)' : 'Charger setting (by hand)', '${o.chargerSettingA.toStringAsFixed(0)} A'),
                row(ar ? 'طاقة من الشبكة' : 'Grid energy', '${(o.acWh / 1000).toStringAsFixed(1)} kWh'),
                row(ar ? 'إلى البطارية (تقريباً)' : 'Into battery (≈ approx.)', '${(o.batteryWh / 1000).toStringAsFixed(1)} kWh'),
                if (o.endSocEstimatePct != null)
                  Row(children: [
                    Expanded(child: row(ar ? 'نسبة الشحن الناتجة' : 'Resulting SoC', '≈ ${o.endSocEstimatePct!.toStringAsFixed(0)} %')),
                    const SizedBox(width: 6),
                    AssistantTag(ar ? kApproxAr : kApproxEn, p.accent),
                  ]),
                row(ar ? 'القدرة' : 'Power', '${(o.powerW / 1000).toStringAsFixed(2)} kW'),
                row(ar ? 'المدة' : 'Duration', duration(o.duration, lang)),
                row(ar ? 'الانتهاء (بدون إيقاف)' : 'Done (no pauses)', when(o.completion, now, lang)),
                row(ar ? 'خطر الإيقاف من حمل المنزل' : 'House-load pause risk', pauseRiskLabel(o.pauseRisk, lang)),
                if (o.pauseCount > 0) row(ar ? 'الانتهاء مع الإيقاف' : 'Done with pauses', when(o.completionWithPauses, now, lang)),
                row(ar ? 'التكلفة' : 'Cost', '${o.costEgp.toStringAsFixed(2)} EGP'),
                if (o.tiersCrossed.isNotEmpty)
                  row(ar ? 'تخطي شريحة' : 'Tier crossed', o.tiersCrossed.map((t) => '${t.toStringAsFixed(0)} kWh').join(', ')),
                if (o.stop.at != null) row(ar ? 'إيقاف عند' : 'Stop at', ar ? '${(o.acWh / 1000).toStringAsFixed(1)} ك.و.س أو ${when(o.stop.at!, now, lang)}' : '${(o.acWh / 1000).toStringAsFixed(1)} kWh or ${when(o.stop.at!, now, lang)}'),
                const SizedBox(height: Space.sm),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: OutlinedButton.icon(
                    key: Key('plan-review-${o.id}'),
                    onPressed: onReview,
                    icon: const Icon(Icons.fact_check_outlined, size: 18),
                    label: Text(ar ? 'مراجعة وموافقة' : 'Review & approve'),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Everything the user approves, and the ONLY approve button.
class PlanConfirmationScreen extends StatelessWidget {
  const PlanConfirmationScreen({super.key, required this.controller, required this.optionId});
  final AssistantController controller;
  final String optionId;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = controller.result;
    final o = r?.option(optionId);
    final lang = controller.lang;
    final ar = lang == 'ar';
    return Scaffold(
      body: Column(children: [
        const SimulationModeBanner(),
        Expanded(
          child: SafeArea(
            top: false,
            child: o == null
                ? Center(child: Text(context.trs('This plan is no longer available.')))
                : Directionality(
                    textDirection: _dir(lang),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.huge),
                      children: [
                        Row(children: [
                          IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back_rounded)),
                          Expanded(child: Text(ar ? 'تأكيد الخطة' : 'Confirm plan', style: Theme.of(context).textTheme.titleLarge)),
                        ]),
                        Container(
                          key: const Key('virtual-only-label'),
                          padding: const EdgeInsets.all(Space.md),
                          decoration: BoxDecoration(color: SimulationModeBanner.color, borderRadius: Radii.control),
                          child: Text(
                            ar ? 'تنفيذ افتراضي فقط — VIRTUAL EXECUTION ONLY' : 'VIRTUAL EXECUTION ONLY',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: 1),
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        PlanCard(option: o, result: r!, lang: lang, selected: true, recommended: r.recommendedId == o.id, onTap: () {}, onReview: () {}),
                        AppCard(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(ar ? 'اضبط بيدك' : 'Set by hand', style: AppType.overline(p)),
                            const SizedBox(height: 4),
                            Text(
                              ar
                                  ? 'اضبط الشاحن المحمول على ${o.chargerSettingA.toStringAsFixed(0)} أمبير. الصندوق يشغّل ويوقف فقط ولا يغيّر التيار.'
                                  : 'Set the portable charger to ${o.chargerSettingA.toStringAsFixed(0)} A. The box only switches it ON/OFF; it cannot change the current.',
                              key: const Key('confirm-charger-setting'),
                            ),
                            const SizedBox(height: Space.md),
                            Text(ar ? 'الافتراضات' : 'Assumptions', style: AppType.overline(p)),
                            const SizedBox(height: 4),
                            for (final a in o.assumptions) Text('• $a', style: const TextStyle(fontSize: 12)),
                            const SizedBox(height: Space.sm),
                            Text(tariffCaveat(lang), style: const TextStyle(fontSize: 12)),
                            if (o.endSocEstimatePct != null) Text(socCaveat(lang), style: const TextStyle(fontSize: 12)),
                          ]),
                        ),
                        const SizedBox(height: Space.lg),
                        if (!o.feasible)
                          Padding(
                            padding: const EdgeInsets.only(bottom: Space.sm),
                            child: Text(ar ? 'هذه الخطة لا تلحق الموعد — يمكنك تجربتها في المحاكي مع ذلك.' : 'This plan misses the deadline — you can still try it in the Simulator.',
                                style: TextStyle(color: p.warning, fontSize: 12.5)),
                          ),
                        FilledButton.icon(
                          key: const Key('assistant-approve'),
                          style: FilledButton.styleFrom(backgroundColor: SimulationModeBanner.color, minimumSize: const Size.fromHeight(48)),
                          onPressed: controller.simulatorAvailable
                              ? () {
                                  final approval = controller.approveFromConfirmationButton(o.id);
                                  final out = controller.execute(approval);
                                  Navigator.of(context).pop(out);
                                }
                              : null,
                          icon: const Icon(Icons.science_rounded),
                          label: Text(ar ? 'موافقة وتشغيل في المحاكي' : 'Approve & run in Simulator'),
                        ),
                        if (!controller.simulatorAvailable)
                          Padding(
                            padding: const EdgeInsets.only(top: Space.sm),
                            child: Text(context.trs('Available only in Simulator mode.'), style: TextStyle(color: p.warning, fontSize: 12)),
                          ),
                        const SizedBox(height: Space.sm),
                        OutlinedButton(onPressed: () => Navigator.of(context).maybePop(), child: Text(ar ? 'إلغاء' : 'Cancel')),
                      ],
                    ),
                  ),
          ),
        ),
      ]),
    );
  }
}

/// Live progress of the approved plan vs the Twin prediction.
class _ExecutionProgress extends StatelessWidget {
  const _ExecutionProgress({required this.controller});
  final AssistantController controller;

  @override
  Widget build(BuildContext context) {
    final sim = controller.simulator()!;
    final ex = controller.execution!;
    final lang = controller.lang;
    return AnimatedBuilder(
      animation: sim,
      builder: (context, _) {
        final s = sim.summary();
        final p = context.palette;
        final small = Theme.of(context).textTheme.bodySmall;
        final pausedSim = s?.paused.values.fold(Duration.zero, (a, b) => a + b) ?? Duration.zero;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader(lang == 'ar' ? 'التنفيذ في المحاكي' : 'Running in the Simulator', padding: const EdgeInsets.fromLTRB(4, Space.md, 4, Space.sm)),
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(sim.snapshot.state.wire, key: const Key('assistant-exec-state'), style: AppType.valueSmall(p))),
                AssistantTag(context.trs('SIMULATED'), SimulationModeBanner.color),
              ]),
              const SizedBox(height: Space.xs),
              Text('Sim time ${hhmm(sim.snapshot.simTime)} · plan ${planTitle(ex.plan, lang)}', style: small),
              Text('Energy ${((s?.energyWh ?? 0) / 1000).toStringAsFixed(2)} of ${(ex.plan.acWh / 1000).toStringAsFixed(1)} kWh', style: small),
              Text('Twin: done ${hhmm(ex.plan.completion)} nominal, ${hhmm(ex.plan.completionWithPauses)} with ${ex.plan.expectedPause.inMinutes} min projected pauses', style: small),
              Text('Simulator: ${s?.completionTime == null ? 'not done yet' : 'done ${hhmm(s!.completionTime!)}'}, paused ${pausedSim.inMinutes} min', style: small),
            ]),
          ),
          if (s != null) Padding(padding: const EdgeInsets.only(top: Space.sm), child: TwinSimComparisonCard(comparison: compareTwinAndSim(s))),
        ]);
      },
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({required this.controller, required this.busy, required this.onSend});
  final TextEditingController controller;
  final bool busy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.sm, Space.sm),
      decoration: BoxDecoration(color: p.surface, border: Border(top: BorderSide(color: p.border))),
      child: Row(children: [
        Expanded(
          child: TextField(
            key: const Key('assistant-input'),
            controller: controller,
            minLines: 1,
            maxLines: 4,
            maxLength: 2000,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => onSend(),
            decoration: const InputDecoration(hintText: 'Your charging goal… / هدف الشحن…', isDense: true),
          ),
        ),
        const SizedBox(width: Space.sm),
        IconButton.filled(
          key: const Key('assistant-send'),
          onPressed: busy ? null : onSend,
          icon: busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded),
        ),
      ]),
    );
  }
}

// ───────────────────────── Manual goal form (fallback) ─────────────────────────

Future<void> showManualGoalForm(BuildContext context, AssistantController c) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ManualGoalForm(controller: c),
      ),
    );

class ManualGoalForm extends StatefulWidget {
  const ManualGoalForm({super.key, required this.controller});
  final AssistantController controller;
  @override
  State<ManualGoalForm> createState() => _ManualGoalFormState();
}

class _ManualGoalFormState extends State<ManualGoalForm> {
  final _cur = TextEditingController();
  final _tgt = TextEditingController();
  final _cap = TextEditingController();
  final _kwh = TextEditingController();
  final _amps = TextEditingController();
  final _deadline = TextEditingController();
  final _later = TextEditingController();
  bool _kwhMode = false;
  String _day = 'unspecified';
  bool _noDeadline = false;
  AssistantIntentKind _kind = AssistantIntentKind.setGoal;
  List<String> _errors = const [];

  @override
  void initState() {
    super.initState();
    final g = widget.controller.goal;
    String f(double? v) => v == null ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString());
    _cur.text = f(g.currentSocPct);
    _tgt.text = f(g.targetSocPct);
    _cap.text = f(g.batteryCapacityKwh);
    _kwh.text = f(g.targetKwh);
    _amps.text = f(g.chargerSettingA);
    _kwhMode = g.kwhMode;
    _noDeadline = g.noDeadline;
    if (g.deadline != null) _deadline.text = hhmm(g.deadline!);
    if (g.compareStart != null) _later.text = hhmm(g.compareStart!);
  }

  @override
  void dispose() {
    for (final t in [_cur, _tgt, _cap, _kwh, _amps, _deadline, _later]) {
      t.dispose();
    }
    super.dispose();
  }

  double? _d(TextEditingController t) => double.tryParse(t.text.trim().replaceAll(',', '.'));

  void _submit() {
    final c = widget.controller;
    final now = DateTime.now();
    final errs = <String>[];
    DateTime? clock(TextEditingController t, String day) {
      final s = t.text.trim();
      if (s.isEmpty) return null;
      if (!RegExp(r'^([01][0-9]|2[0-3]):[0-5][0-9]$').hasMatch(s)) {
        errs.add('Use 24-hour HH:MM (e.g. 07:00).');
        return null;
      }
      final r = resolveClock(s, day, now);
      if (r.time == null) errs.add(goalErrorText(const GoalError(GoalField.deadline, GoalErrorCode.deadlinePassed), c.lang));
      return r.time;
    }

    final g = GoalDraft(
      currentSocPct: _kwhMode ? null : _d(_cur),
      targetSocPct: _kwhMode ? null : _d(_tgt),
      batteryCapacityKwh: _kwhMode ? null : _d(_cap),
      targetKwh: _kwhMode ? _d(_kwh) : null,
      chargerSettingA: _d(_amps),
      deadline: _noDeadline ? null : clock(_deadline, _day),
      noDeadline: _noDeadline,
      compareStart: _kind == AssistantIntentKind.comparePlans ? clock(_later, 'unspecified') : null,
    );
    final check = c.checkManual(g, _kind);
    errs.addAll(check.errors.map((e) => goalErrorText(e, c.lang)));
    errs.addAll(check.missing.map((f) => fieldQuestion(f, c.lang)));
    if (errs.isNotEmpty) {
      setState(() => _errors = errs);
      return;
    }
    c.submitManual(g, _kind);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget num(TextEditingController t, String label, String key) => TextField(
          key: Key(key),
          controller: t,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, isDense: true),
        );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(context.trs('Manual goal'), style: Theme.of(context).textTheme.titleMedium),
        Text(context.trs('Same validation and Digital Twin numbers as the chat — no AI involved.'), style: Theme.of(context).textTheme.bodySmall),
        SizedBox(height: Space.md),
        DropdownButtonFormField<AssistantIntentKind>(
          key: Key('form-kind'),
          initialValue: _kind,
          decoration: InputDecoration(labelText: context.trs('What do you want?'), isDense: true),
          items: [
            DropdownMenuItem(value: AssistantIntentKind.setGoal, child: Text(context.trs('Plan a goal'))),
            DropdownMenuItem(value: AssistantIntentKind.checkFeasibility, child: Text(context.trs('Check feasibility'))),
            DropdownMenuItem(value: AssistantIntentKind.comparePlans, child: Text(context.trs('Compare now vs later'))),
            DropdownMenuItem(value: AssistantIntentKind.estimateCost, child: Text(context.trs('Estimate cost'))),
          ],
          onChanged: (v) => setState(() => _kind = v ?? _kind),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.trs('Give kWh directly (no SoC)')),
          value: _kwhMode,
          onChanged: (v) => setState(() => _kwhMode = v),
        ),
        if (_kwhMode)
          num(_kwh, 'kWh to add from the grid (0.1–200)', 'form-kwh')
        else ...[
          num(_cur, 'Current battery % (from the car, 0–100)', 'form-current'),
          num(_tgt, 'Target battery %', 'form-target'),
          num(_cap, 'Usable battery capacity kWh (5–200)', 'form-capacity'),
        ],
        num(_amps, 'Portable charger setting A (6–20, blank = current)', 'form-amps'),
        const SizedBox(height: Space.sm),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('form-deadline'),
              controller: _deadline,
              enabled: !_noDeadline,
              decoration: InputDecoration(labelText: context.trs('Ready by (HH:MM)'), isDense: true),
            ),
          ),
          const SizedBox(width: Space.sm),
          DropdownButton<String>(
            value: _day,
            items: const [
              DropdownMenuItem(value: 'unspecified', child: Text('next')),
              DropdownMenuItem(value: 'today', child: Text('today')),
              DropdownMenuItem(value: 'tomorrow', child: Text('tomorrow')),
            ],
            onChanged: _noDeadline ? null : (v) => setState(() => _day = v ?? _day),
          ),
        ]),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.trs('No deadline')),
          value: _noDeadline,
          onChanged: (v) => setState(() => _noDeadline = v ?? false),
        ),
        if (_kind == AssistantIntentKind.comparePlans)
          TextField(key: const Key('form-later'), controller: _later, decoration: InputDecoration(labelText: context.trs('Later start to compare (HH:MM)'), isDense: true)),
        for (final e in _errors) Padding(padding: const EdgeInsets.only(top: 4), child: Text(e, style: TextStyle(color: p.critical, fontSize: 12))),
        const SizedBox(height: Space.md),
        FilledButton(key: const Key('form-submit'), onPressed: _submit, child: Text(context.trs('Compute with the Digital Twin'))),
      ]),
    );
  }
}
