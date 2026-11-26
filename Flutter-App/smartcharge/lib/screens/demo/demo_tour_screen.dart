import 'package:flutter/material.dart';

import '../../ai/ai_answer.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../demo/demo_tour.dart';
import '../../egypt/cliff.dart';
import '../../state/app_settings.dart';
import '../../twin/run_visuals.dart';
import '../../twin/twin_run.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/twin/run_scene.dart';
import '../simulator/simulation_banner.dart';

const _sim = Color(0xFFB98BFF);

/// Opens the guided demo tour (Settings / Simulator).
Future<void> openDemoTour(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DemoTourScreen()));

class DemoTourScreen extends StatefulWidget {
  const DemoTourScreen({super.key, this.initialLang = 'ar'});

  /// Arabic by default (presenter can switch to English in the header).
  final String initialLang;

  @override
  State<DemoTourScreen> createState() => _DemoTourScreenState();
}

class _DemoTourScreenState extends State<DemoTourScreen> {
  DemoTour? _tour;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tour != null) return;
    final svc = context.services;
    _tour = DemoTour(
      control: () => svc.twinRun.control(),
      run: svc.twinRun,
      ai: svc.ai,
      tariff: svc.settings.tariff,
      lang: widget.initialLang, // Arabic by default; English selectable.
    );
    if (_tour!.available) _tour!.start();
  }

  @override
  void dispose() {
    _tour?.dispose();
    super.dispose();
  }

  Future<void> _switchToSimulation() async {
    final svc = context.services;
    svc.settings.connectionMode = ConnectionMode.simulator;
    await svc.connect();
    if (mounted) await _tour!.start();
  }

  @override
  Widget build(BuildContext context) {
    final tour = _tour!;
    final run = context.twinRun;
    return Scaffold(
      body: Column(children: [
        const SimulationModeBanner(),
        Expanded(
          child: ListenableBuilder(
            listenable: Listenable.merge([tour, run, context.wallbox]),
            builder: (context, _) {
              final ar = tour.lang == 'ar';
              final p = context.palette;
              final t = Theme.of(context).textTheme;
              return Directionality(
                textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
                child: SafeArea(
                  top: false,
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Space.sm, Space.xs, Space.sm, 0),
                      child: Row(children: [
                        IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close_rounded)),
                        Expanded(child: Text(ar ? 'جولة العرض' : 'Demo tour', style: t.titleLarge)),
                        SegmentedButton<String>(
                          key: const Key('tour-lang'),
                          segments: const [ButtonSegment(value: 'ar', label: Text('عربي')), ButtonSegment(value: 'en', label: Text('EN'))],
                          selected: {tour.lang},
                          onSelectionChanged: (s) => tour.setLang(s.first),
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                        ),
                      ]),
                    ),
                    // Step dots.
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Space.sm),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        for (var i = 0; i < TourStep.values.length; i++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOut,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            width: i == tour.index ? 18 : 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: i <= tour.index ? _sim : p.borderStrong,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                      ]),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.lg),
                        children: [
                          Text('${tour.index + 1}/${TourStep.values.length} · ${tour.title}', key: const Key('tour-title'), style: t.titleMedium),
                          const SizedBox(height: Space.sm),
                          // Presenter caption.
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 300),
                            switchInCurve: Curves.easeOut,
                            child: Container(
                              key: ValueKey('${tour.index}-${tour.lang}'),
                              padding: const EdgeInsets.all(Space.md),
                              decoration: BoxDecoration(
                                color: _sim.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(Radii.md),
                                border: Border.all(color: _sim.withValues(alpha: 0.4)),
                              ),
                              child: Text(tour.text, key: const Key('tour-caption'), style: t.bodyLarge?.copyWith(height: 1.45)),
                            ),
                          ),
                          const SizedBox(height: Space.md),
                          if (!tour.available)
                            AppCard(
                              padding: const EdgeInsets.all(Space.md),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(ar ? 'الجولة تعمل على الجهاز الافتراضي فقط.' : 'The tour runs on the virtual wallbox only.'),
                                const SizedBox(height: Space.sm),
                                FilledButton(
                                  key: const Key('tour-switch-sim'),
                                  onPressed: _switchToSimulation,
                                  child: Text(ar ? 'التبديل إلى وضع المحاكاة' : 'Switch to Simulation mode'),
                                ),
                              ]),
                            )
                          else
                            _StepBody(tour: tour, run: run),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.md),
                      child: Row(children: [
                        OutlinedButton.icon(
                          key: const Key('tour-back'),
                          onPressed: tour.first || tour.working ? null : tour.back,
                          icon: Icon(ar ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded),
                          label: Text(ar ? 'السابق' : 'Back'),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          key: const Key('tour-next'),
                          style: FilledButton.styleFrom(backgroundColor: SimulationModeBanner.color),
                          onPressed: tour.working || !tour.available ? null : (tour.last ? () => Navigator.of(context).maybePop() : tour.next),
                          icon: Icon(tour.last ? Icons.check_rounded : (ar ? Icons.arrow_back_rounded : Icons.arrow_forward_rounded)),
                          label: Text(tour.last ? (ar ? 'إنهاء' : 'Finish') : (ar ? 'التالي' : 'Next')),
                        ),
                      ]),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}

class _StepBody extends StatelessWidget {
  const _StepBody({required this.tour, required this.run});
  final DemoTour tour;
  final TwinRunController run;

  @override
  Widget build(BuildContext context) {
    final ar = tour.lang == 'ar';
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final c = tour.control();
    final snap = c?.snapshot;
    Widget answer(AiAnswer? a) => a == null
        ? const TypingIndicator()
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AiSourceBadge(source: a.source),
            const SizedBox(height: 4),
            Directionality(
              textDirection: a.lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
              child: RevealText(a.text, style: t.bodyMedium, reduceMotion: context.settings.reduceEffects),
            ),
          ]);
    Widget readings() {
      final m = snap?.measurements;
      String f(double? v, int d, String u) => v == null ? '—' : '${v.toStringAsFixed(d)} $u';
      return AppCard(
        padding: const EdgeInsets.all(Space.md),
        child: Wrap(spacing: Space.lg, runSpacing: Space.sm, children: [
          for (final (l, v) in [
            (ar ? 'الحالة' : 'State', snap?.state.name ?? '—'),
            (ar ? 'الجهد' : 'Voltage', f(m?.voltage, 0, 'V')),
            (ar ? 'التيار' : 'Current', f(m?.current, 1, 'A')),
            (ar ? 'القدرة' : 'Power', f(m?.power == null ? null : m!.power! / 1000, 2, 'kW')),
            ('RFID', snap?.rfid.name ?? '—'),
            (ar ? 'الكونتاكتور' : 'Contactor', snap == null ? '—' : (snap.contactorClosed ? 'ON (SIM)' : 'OFF')),
          ])
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l, style: AppType.overline(p).copyWith(fontSize: 9)),
              Text(v, textDirection: TextDirection.ltr, style: AppType.mono(p).copyWith(fontSize: 15, fontWeight: FontWeight.w700, color: p.textPrimary)),
            ]),
          const DataBadge('SIMULATED', color: _sim),
        ]),
      );
    }

    Widget scene() {
      final m = run.snapshot?.measurements;
      final vis = visualsFor(phase: run.phase, powerW: m?.power ?? 0, socPct: run.socEstimatePct, speed: run.speed, voltageSag: run.voltageSag);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        RunScene(
          visuals: vis,
          reduceEffects: context.settings.reduceEffects,
          simulatedLabel: ar ? 'محاكاة' : 'SIMULATED',
          safetyStopLabel: ar ? 'إيقاف أمان' : 'SAFETY STOP',
          powerLabel: m?.power == null ? null : '${(m!.power! / 1000).toStringAsFixed(2)} kW',
          socLabel: run.socEstimatePct == null ? null : '${run.socEstimatePct!.round()} % ${ar ? 'تقديري' : 'est.'}',
        ),
        const SizedBox(height: Space.sm),
        Text(
          // After a safety stop the session is closed: show its recorded totals.
          '${run.speed}× · ${(run.facts?.energyKwh ?? 0).toStringAsFixed(2)} kWh · ≈ ${(run.facts?.costEgp ?? 0).toStringAsFixed(1)} EGP',
          textDirection: TextDirection.ltr,
          textAlign: ar ? TextAlign.right : TextAlign.left,
          style: AppType.mono(p).copyWith(fontSize: 13),
        ),
      ]);
    }

    switch (tour.step) {
      case TourStep.dashboard:
      case TourStep.rfid:
        return readings();
      case TourStep.goal:
        final dep = tour.goal['departureAtMs'] as num?;
        final depT = dep == null ? null : DateTime.fromMillisecondsSinceEpoch(dep.toInt());
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Container(
              padding: const EdgeInsets.all(Space.md),
              decoration: BoxDecoration(color: p.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(Radii.md)),
              child: Text(tourGoalText, key: const Key('tour-goal-text'), textDirection: TextDirection.rtl, style: t.bodyLarge),
            ),
          ),
          const SizedBox(height: Space.sm),
          Wrap(spacing: Space.sm, runSpacing: 4, children: [
            Chip(label: Text('${ar ? 'جاهزة' : 'Ready by'}: ${depT == null ? '—' : '${depT.hour.toString().padLeft(2, '0')}:${depT.minute.toString().padLeft(2, '0')}'} (${ar ? 'من النص' : 'parsed'})')),
            Chip(label: Text('${ar ? 'الآن' : 'Now'}: 30 % (${ar ? 'إدخالك' : 'your input'})')),
            Chip(label: Text('${ar ? 'الهدف' : 'Target'}: 80 % (${ar ? 'إدخالك' : 'your input'})')),
            Chip(label: Text('${ar ? 'السعة' : 'Capacity'}: 40 kWh')),
            const Chip(label: Text('16 A')),
          ]),
          const SizedBox(height: 4),
          const AiSourceBadge(source: AiSource.offline),
        ]);
      case TourStep.plan:
        final plan = tour.plannerResponse?['plan'] as Map?;
        final scen = (plan?['scenarios'] as List?)?.cast<Map>() ?? const [];
        final rec = scen.where((s) => s['id'] == plan?['recommendedId']).firstOrNull;
        String hm(Object? ms) {
          if (ms is! num) return '—';
          final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
          return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
        }

        final sn = tour.simulatedNow;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            ar
                ? 'الساعة (محاكاة): ${sn.hour.toString().padLeft(2, '0')}:${sn.minute.toString().padLeft(2, '0')} مساءً'
                : 'Simulated clock: ${sn.hour.toString().padLeft(2, '0')}:${sn.minute.toString().padLeft(2, '0')}',
            style: t.bodySmall?.copyWith(color: _sim),
          ),
          const SizedBox(height: 4),
          if (rec != null)
            AppCard(
              key: const Key('tour-plan'),
              padding: const EdgeInsets.all(Space.md),
              child: Text(
                '${ar ? 'البدء' : 'Start'} ${hm(rec['startMs'])} → ${ar ? 'الانتهاء' : 'done'} ${hm(rec['completionMs'])} · '
                '${(((rec['energyWh'] as num?) ?? 0) / 1000).toStringAsFixed(1)} kWh · ≈ ${((rec['estimatedCost'] as num?) ?? 0).toStringAsFixed(0)} EGP · '
                '${rec['feasible'] == true ? (ar ? 'ممكنة' : 'feasible') : (ar ? 'غير ممكنة' : 'not feasible')}',
                style: AppType.mono(p).copyWith(fontSize: 13),
              ),
            ),
          const SizedBox(height: Space.sm),
          AppCard(padding: const EdgeInsets.all(Space.md), child: answer(tour.planExplanation)),
        ]);
      case TourStep.run:
        return scene();
      case TourStep.fault:
      case TourStep.safetyStop:
        final ex = run.eventExplanation;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          scene(),
          const SizedBox(height: Space.sm),
          AppCard(
            padding: const EdgeInsets.all(Space.md),
            borderColor: p.critical.withValues(alpha: 0.6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Edge-AI: ${run.anomaly.label}', style: t.titleSmall?.copyWith(color: p.critical)),
              if (tour.step == TourStep.safetyStop)
                Text(
                  '${ar ? 'الكونتاكتور' : 'Contactor'}: ${run.snapshot?.contactorClosed == true ? 'ON' : 'OFF'} · '
                  '${ar ? 'الأعطال' : 'Faults'}: ${run.snapshot?.faults.map((f) => f.wire).join(', ') ?? '—'}',
                  style: AppType.mono(p).copyWith(fontSize: 12),
                ),
              const SizedBox(height: 6),
              if (run.explaining) const TypingIndicator() else answer(ex),
            ]),
          ),
        ]);
      case TourStep.summary:
        final f = run.facts;
        final cliff = f == null ? null : CliffAnalysis.of(tour.tariff, monthToDateKwh: tour.monthToDateKwh, sessionKwh: f.energyKwh);
        final full = CliffAnalysis.of(tour.tariff, monthToDateKwh: tour.monthToDateKwh, sessionKwh: 13.3 * 8);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppCard(
            key: const Key('tour-summary'),
            padding: const EdgeInsets.all(Space.md),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (f != null)
                Text('${f.energyKwh.toStringAsFixed(2)} kWh · ${f.duration.inMinutes} min · ≈ ${f.costEgp.toStringAsFixed(1)} EGP',
                    style: AppType.mono(p).copyWith(fontSize: 13)),
              const SizedBox(height: 6),
              answer(run.summaryExplanation),
            ]),
          ),
          const SizedBox(height: Space.sm),
          AppCard(
            key: const Key('tour-cliff'),
            padding: const EdgeInsets.all(Space.md),
            borderColor: p.warning.withValues(alpha: 0.6),
            child: Text(
              ar
                  ? 'شريحة 650 ك.و.س: الشهر ≈ ${tour.monthToDateKwh.round()} ك.و.س (محاكاة). هذه الجلسة ≈ ${cliff?.sessionCostEgp.toStringAsFixed(1) ?? '—'} جنيه. شحن أسبوع كامل (≈ ${(13.3 * 8).round()} ك.و.س) يعبر 650 ويكلّف ≈ ${full.sessionCostEgp.round()} جنيه بدل ≈ ${full.atCurrentRateEgp.round()}.'
                  : '650 kWh cliff: month ≈ ${tour.monthToDateKwh.round()} kWh (simulated). This session ≈ ${cliff?.sessionCostEgp.toStringAsFixed(1) ?? '—'} EGP. A week of charging (≈ ${(13.3 * 8).round()} kWh) crosses 650 and costs ≈ ${full.sessionCostEgp.round()} EGP instead of ≈ ${full.atCurrentRateEgp.round()}.',
              style: t.bodyMedium,
            ),
          ),
        ]);
      case TourStep.limits:
        return AppCard(key: const Key('tour-limits'), padding: const EdgeInsets.all(Space.md), child: answer(tour.limitsAnswer));
    }
  }
}
