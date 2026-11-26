import 'package:flutter/material.dart';

import '../../ai/ai_answer.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../egypt/cliff.dart';
import '../../l10n/l10n.dart';
import '../../twin/run_visuals.dart';
import '../../twin/twin_run.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/twin/run_scene.dart';
import '../simulator/simulation_banner.dart';

const _simColor = Color(0xFFB98BFF);

/// Live "Run in Simulation" of a Twin plan on the VIRTUAL wallbox (Demo Mode).
class RunView extends StatefulWidget {
  const RunView({super.key});

  @override
  State<RunView> createState() => _RunViewState();
}

class _RunViewState extends State<RunView> {
  // Editable plan chips (user-entered; the box cannot read the car).
  double _start = 30, _target = 80, _cap = 40, _amps = 16;
  TimeOfDay? _readyBy = const TimeOfDay(hour: 7, minute: 0);
  bool _seeded = false;
  int _seenDraft = 0;

  void _adoptDraft(TwinRunController run) {
    final d = run.draft;
    if (d == null || run.draftVersion == _seenDraft || run.active) return;
    _seenDraft = run.draftVersion;
    _start = d.startSocPct;
    _target = d.targetSocPct;
    _cap = d.capacityKwh;
    _amps = d.chargerSettingA >= 18 ? 20 : 16;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    final p = context.twinRun.plan;
    final s = context.settings;
    if (p != null) {
      _start = p.startSocPct;
      _target = p.targetSocPct;
      _cap = p.capacityKwh;
      _amps = p.chargerSettingA;
    } else {
      _cap = s.vehicleCapacityKwh ?? _cap;
    }
  }

  bool get _ar => context.lang == AppLanguage.ar;
  String _t(String en, String ar) => _ar ? ar : en;

  RunPlan _plan() => RunPlan(
        capacityKwh: _cap,
        startSocPct: _start,
        targetSocPct: _target,
        chargerSettingA: _amps,
        monthToDateKwh: context.cost.snapshot.totalKwh,
        tariff: context.settings.tariff,
        label: 'Twin run',
      );

  Future<void> _run() async {
    final run = context.twinRun;
    run.lang = _ar ? 'ar' : 'en';
    final ok = await run.start(_plan());
    if (!ok && mounted && !run.available) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('Switch to Simulation mode first (Settings → Connection).', 'فعّل وضع المحاكاة أولًا (الإعدادات ← الاتصال).'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = context.twinRun;
    return ListenableBuilder(
      listenable: Listenable.merge([run, context.settings]),
      builder: (context, _) {
        _adoptDraft(run);
        final p = context.palette;
        final snap = run.snapshot;
        final m = snap?.measurements;
        final live = run.active || run.phase == RunPhase.finished || run.phase == RunPhase.stopped;
        final soc = live ? run.socEstimatePct : _start;
        final vis = visualsFor(
          phase: run.phase,
          powerW: live ? (m?.power ?? 0) : 0,
          socPct: soc,
          speed: run.speed,
          voltageSag: run.voltageSag,
        );
        final side = ((MediaQuery.sizeOf(context).width - 640) / 2).clamp(Space.gutter, double.infinity);
        return ListView(
          padding: EdgeInsets.fromLTRB(side, Space.sm, side, Space.huge),
          children: [
            RunScene(
              key: const Key('twin-run-scene'),
              visuals: vis,
              reduceEffects: context.settings.reduceEffects,
              simulatedLabel: _t('SIMULATED', 'محاكاة'),
              safetyStopLabel: _t('SAFETY STOP', 'إيقاف أمان'),
              powerLabel: live && m?.power != null ? '${((m!.power ?? 0) / 1000).toStringAsFixed(2)} kW' : null,
              socLabel: soc == null ? null : '${soc.toStringAsFixed(0)} % ${_t('est.', 'تقديري')}',
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _t('Battery % is estimated from the start value you entered — the wallbox cannot read the car. All values are SIMULATED; costs are ≈.',
                    'نسبة البطارية تقديرية من قيمة البداية التي أدخلتها — الجهاز لا يقرأ السيارة. كل القيم محاكاة والتكلفة تقريبية ≈.'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
              ),
            ),
            if (!run.available)
              Padding(
                padding: const EdgeInsets.only(top: Space.md),
                child: AppCard(
                  padding: const EdgeInsets.all(Space.md),
                  child: Text(_t('Live runs use the virtual wallbox. Switch to Simulation mode (Settings → Connection) to run plans.',
                      'التشغيل الحي يستخدم الجهاز الافتراضي. فعّل وضع المحاكاة (الإعدادات ← الاتصال) لتشغيل الخطط.')),
                ),
              ),
            SectionHeader(_t('Plan', 'الخطة'), trailing: DataBadge(_t('YOUR INPUT', 'إدخالك'), color: p.textSecondary)),
            _chips(context, enabled: !run.active),
            const SizedBox(height: Space.sm),
            _PlanCard(plan: _plan(), readyBy: _readyBy, ar: _ar),
            const SizedBox(height: Space.md),
            _controls(context, run),
            if (live && snap != null) ...[
              SectionHeader(_t('Live (simulated)', 'مباشر (محاكاة)'), trailing: const DataBadge('SIMULATED', color: _simColor)),
              _Counters(run: run, ar: _ar),
              const SizedBox(height: Space.md),
              _Timeline(run: run, ar: _ar),
              SectionHeader(_t('Inject an event', 'حقن حدث'), trailing: const DataBadge('SIM ONLY', color: _simColor)),
              Wrap(spacing: Space.sm, runSpacing: Space.xs, children: [
                for (final e in RunEvent.values)
                  ActionChip(
                    key: Key('run-event-${e.name}'),
                    avatar: Icon(_eventIcon(e), size: 16),
                    label: Text(_ar ? e.ar : e.en, style: const TextStyle(fontSize: 12)),
                    onPressed: run.active || run.phase == RunPhase.fault ? () => run.inject(e) : null,
                  ),
              ]),
              SectionHeader('Edge-AI', trailing: const DataBadge('SIM STREAM', color: _simColor)),
              _EdgeAiCard(run: run, ar: _ar),
              if (run.log.isNotEmpty) ...[
                SectionHeader(_t('Timeline', 'السجل')),
                AppCard(
                  padding: const EdgeInsets.all(Space.md),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final e in run.log.take(10))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text('${Fmt.time(e.simTime)}  ${e.text}',
                            style: AppType.mono(p).copyWith(fontSize: 11, color: e.critical ? p.critical : p.textSecondary)),
                      ),
                  ]),
                ),
              ],
            ],
            if (run.phase == RunPhase.finished || run.phase == RunPhase.stopped || run.phase == RunPhase.fault) ...[
              SectionHeader(_t('Session summary', 'ملخص الجلسة'), trailing: const DataBadge('SIMULATED', color: _simColor)),
              _Summary(run: run, ar: _ar),
            ],
          ],
        );
      },
    );
  }

  static IconData _eventIcon(RunEvent e) => switch (e) {
        RunEvent.gridSag => Icons.trending_down_rounded,
        RunEvent.restoreVoltage => Icons.trending_flat_rounded,
        RunEvent.outage => Icons.power_off_rounded,
        RunEvent.restoreGrid => Icons.power_rounded,
        RunEvent.overcurrentCreep => Icons.bolt_rounded,
        RunEvent.sensorDisconnected => Icons.sensors_off_rounded,
        RunEvent.weldedContactor => Icons.link_off_rounded,
      };

  Widget _chips(BuildContext context, {required bool enabled}) {
    Widget chip(String label, String value, VoidCallback onTap, {Key? key}) => InputChip(
          key: key,
          label: Text('$label: $value', style: const TextStyle(fontSize: 12.5)),
          onPressed: enabled ? onTap : null,
          avatar: const Icon(Icons.edit_rounded, size: 14),
        );
    return Wrap(spacing: Space.sm, runSpacing: Space.xs, children: [
      chip(_t('Now', 'الآن'), '${_start.round()} %', () => _edit(_t('Battery now (from the car)', 'البطارية الآن (من السيارة)'), _start, 0, 99, (v) => _start = v),
          key: const Key('run-chip-start')),
      chip(_t('Target', 'الهدف'), '${_target.round()} %', () => _edit(_t('Target battery', 'النسبة المطلوبة'), _target, 1, 100, (v) => _target = v),
          key: const Key('run-chip-target')),
      chip(_t('Capacity', 'السعة'), '${_cap.round()} kWh', () => _edit(_t('Usable capacity (kWh)', 'السعة (ك.و.س)'), _cap, 5, 200, (v) => _cap = v),
          key: const Key('run-chip-capacity')),
      chip(_t('Ready by', 'جاهزة'), _readyBy == null ? '—' : _readyBy!.format(context), () async {
        final r = await showTimePicker(context: context, initialTime: _readyBy ?? const TimeOfDay(hour: 7, minute: 0));
        if (r != null) setState(() => _readyBy = r);
      }, key: const Key('run-chip-ready')),
      SegmentedButton<double>(
        key: const Key('run-current'),
        segments: const [
          ButtonSegment(value: 16, label: Text('16 A', textDirection: TextDirection.ltr)),
          ButtonSegment(value: 20, label: Text('20 A', textDirection: TextDirection.ltr)),
        ],
        selected: {_amps},
        onSelectionChanged: enabled ? (s) => setState(() => _amps = s.first) : null,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
      ),
    ]);
  }

  Future<void> _edit(String title, double value, double lo, double hi, void Function(double) set) async {
    final c = TextEditingController(text: value.round().toString());
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, keyboardType: TextInputType.number),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t('Cancel', 'إلغاء'))),
          FilledButton(
            onPressed: () {
              final x = double.tryParse(c.text.trim().replaceAll(',', '.'));
              Navigator.pop(ctx, x?.clamp(lo, hi).toDouble());
            },
            child: Text(_t('OK', 'تم')),
          ),
        ],
      ),
    );
    if (v != null) setState(() => set(v));
    if (_target <= _start) setState(() => _target = (_start + 1).clamp(1, 100));
  }

  Widget _controls(BuildContext context, TwinRunController run) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SegmentedButton<int>(
        key: const Key('run-speed'),
        segments: [for (final s in TwinRunController.speeds) ButtonSegment(value: s, label: Text('$s×', textDirection: TextDirection.ltr))],
        showSelectedIcon: false,
        selected: {run.speed},
        onSelectionChanged: (s) => run.setSpeed(s.first),
      ),
      const SizedBox(height: Space.sm),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            key: const Key('run-start'),
            style: FilledButton.styleFrom(backgroundColor: SimulationModeBanner.color),
            onPressed: run.active || !run.available ? null : _run,
            icon: run.phase == RunPhase.authorizing
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.play_arrow_rounded),
            label: Text(run.phase == RunPhase.authorizing ? _t('Virtual card…', 'كارت افتراضي…') : _t('Run in Simulation', 'تشغيل في المحاكاة')),
          ),
        ),
        const SizedBox(width: Space.sm),
        OutlinedButton.icon(
          key: const Key('run-stop'),
          onPressed: run.active ? run.stop : (run.phase == RunPhase.idle ? null : run.reset),
          icon: Icon(run.active ? Icons.stop_rounded : Icons.restart_alt_rounded),
          label: Text(run.active ? _t('Stop', 'إيقاف') : _t('Reset', 'إعادة')),
        ),
      ]),
    ]);
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.plan, required this.readyBy, required this.ar});
  final RunPlan plan;
  final TimeOfDay? readyBy;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final wallKwh = plan.capacityKwh * (plan.targetSocPct - plan.startSocPct) / 100 / 0.9;
    final kw = plan.chargerSettingA * 230 / 1000;
    final hours = wallKwh / kw;
    final now = DateTime.now();
    final finish = now.add(Duration(minutes: (hours * 60).round()));
    DateTime? ready;
    if (readyBy != null) {
      ready = DateTime(now.year, now.month, now.day, readyBy!.hour, readyBy!.minute);
      if (!ready.isAfter(now)) ready = ready.add(const Duration(days: 1));
    }
    final feasible = ready == null || !finish.isAfter(ready);
    final cliff = CliffAnalysis.of(plan.tariff, monthToDateKwh: plan.monthToDateKwh, sessionKwh: wallKwh);
    final alt = plan.chargerSettingA < 20 ? wallKwh / (20 * 0.23) : null;
    String dur(double h) {
      final m = (h * 60).round();
      return ar ? '${m ~/ 60} س ${m % 60} د' : '${m ~/ 60} h ${m % 60} min';
    }
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      borderColor: (feasible ? p.positive : p.warning).withValues(alpha: 0.5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(feasible ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded, color: feasible ? p.positive : p.warning, size: 18),
          const SizedBox(width: 6),
          Expanded(
              child: Text(
                  feasible
                      ? (ar ? 'ممكنة — جاهزة قبل الميعاد' : 'Feasible — ready before the deadline')
                      : (ar ? 'غير ممكنة بهذا التيار قبل الميعاد' : 'Not ready by the deadline at this current'),
                  style: t.titleSmall)),
        ]),
        const SizedBox(height: 6),
        Text(
          ar
              ? 'ابدأ ${Fmt.time(now)} ← انتهاء ≈ ${Fmt.time(finish)} · ${wallKwh.toStringAsFixed(1)} ك.و.س · ${kw.toStringAsFixed(2)} ك.و · ${dur(hours)} · ≈ ${cliff.sessionCostEgp.toStringAsFixed(0)} جنيه'
              : 'Start ${Fmt.time(now)} → done ≈ ${Fmt.time(finish)} · ${wallKwh.toStringAsFixed(1)} kWh · ${kw.toStringAsFixed(2)} kW · ${dur(hours)} · ≈ ${cliff.sessionCostEgp.toStringAsFixed(0)} EGP',
          style: ar ? t.bodySmall?.copyWith(fontSize: 12.5) : AppType.mono(p).copyWith(fontSize: 12),
        ),
        if (alt != null)
          Text(ar ? 'بديل: 20 أمبير ← ${dur(alt)}' : 'Alternative: 20 A → ${dur(alt)}', style: t.bodySmall),
        if (cliff.isCliff)
          Text(
              ar
                  ? 'تنبيه شريحة: الجلسة تعبر ${cliff.boundariesCrossed.map((b) => b.round()).join('/')} ك.و.س (+≈ ${cliff.cliffExtraEgp.round()} جنيه)'
                  : 'Cliff warning: crosses ${cliff.boundariesCrossed.map((b) => b.round()).join('/')} kWh (+≈ ${cliff.cliffExtraEgp.round()} EGP)',
              style: t.bodySmall?.copyWith(color: p.warning)),
      ]),
    );
  }
}

class _Counters extends StatelessWidget {
  const _Counters({required this.run, required this.ar});
  final TwinRunController run;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = run.snapshot!;
    final m = s.measurements;
    final style = AppType.mono(p).copyWith(fontSize: 18, fontWeight: FontWeight.w700, color: p.textPrimary);
    final dur = Duration(milliseconds: (300 / animationScaleFor(run.speed)).round());
    Widget cell(String label, double? v, String Function(double) f) => SizedBox(
          width: 100,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: AppType.overline(p).copyWith(fontSize: 9)),
            AnimatedNumber(value: v, format: f, style: style, duration: dur),
          ]),
        );
    final rem = run.remaining;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Wrap(spacing: Space.md, runSpacing: Space.md, children: [
        cell('kW', m.power == null ? null : m.power! / 1000, (v) => v.toStringAsFixed(2)),
        cell(ar ? 'أمبير' : 'A', m.current, (v) => v.toStringAsFixed(1)),
        cell(ar ? 'فولت' : 'V', m.voltage, (v) => v.toStringAsFixed(0)),
        // After a stop / safety stop the session is closed: keep showing its recorded totals.
        cell('kWh', s.sessionEnergyWh != null ? s.sessionEnergyWh! / 1000 : (run.facts?.energyKwh ?? 0), (v) => v.toStringAsFixed(2)),
        cell('≈ EGP', s.sessionCostEgp ?? run.facts?.costEgp ?? 0, (v) => v.toStringAsFixed(1)),
        cell(ar ? 'البطارية ≈' : 'SoC ≈', run.socEstimatePct, (v) => '${v.toStringAsFixed(0)} %'),
        cell(ar ? 'المتبقي' : 'Remaining', rem?.inMinutes.toDouble(),
            (v) => '${(v ~/ 60)}:${(v.round() % 60).toString().padLeft(2, '0')}'),
      ]),
    );
  }
}

class _Timeline extends StatelessWidget {
  const _Timeline({required this.run, required this.ar});
  final TwinRunController run;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final pr = run.progress;
    final plan = run.plan!;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text('${plan.startSocPct.round()} %', style: AppType.mono(p).copyWith(fontSize: 11)),
          const Spacer(),
          Text('${ar ? 'الساعة (محاكاة)' : 'Sim time'} ${Fmt.time(run.snapshot!.simTime)} · ${run.speed}×', style: AppType.mono(p).copyWith(fontSize: 11)),
          const Spacer(),
          Text('${plan.targetSocPct.round()} %', style: AppType.mono(p).copyWith(fontSize: 11)),
        ]),
        const SizedBox(height: 8),
        LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          return SizedBox(
            height: 22,
            child: Stack(clipBehavior: Clip.none, children: [
              Positioned(left: 0, right: 0, top: 8, child: Container(height: 6, decoration: BoxDecoration(color: p.borderStrong, borderRadius: BorderRadius.circular(3)))),
              Positioned(
                left: 0,
                top: 8,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                  width: w * pr,
                  height: 6,
                  decoration: BoxDecoration(color: statusLightColor(visualsFor(phase: run.phase, powerW: 0).light), borderRadius: BorderRadius.circular(3)),
                ),
              ),
              // "Now" marker.
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOut,
                left: (w * pr - 1).clamp(0, w - 2),
                top: 0,
                child: Container(key: const Key('run-now-marker'), width: 2, height: 22, color: p.textPrimary),
              ),
            ]),
          );
        }),
      ]),
    );
  }
}

class _EdgeAiCard extends StatelessWidget {
  const _EdgeAiCard({required this.run, required this.ar});
  final TwinRunController run;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final warn = run.anomaly.name != 'normal';
    final ex = run.eventExplanation;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      borderColor: warn ? p.critical.withValues(alpha: 0.6) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(warn ? Icons.warning_amber_rounded : Icons.verified_outlined, size: 18, color: warn ? p.critical : p.positive),
          const SizedBox(width: 6),
          Expanded(child: Text('${ar ? 'التصنيف' : 'Class'}: ${run.anomaly.label}', style: t.titleSmall)),
          if (warn && !run.explaining)
            TextButton(onPressed: run.explainEvent, child: Text(ar ? 'اشرح' : 'Explain')),
        ]),
        if (run.explaining) const Padding(padding: EdgeInsets.only(top: 6), child: TypingIndicator()),
        if (ex != null && !run.explaining) ...[
          const SizedBox(height: 6),
          AiSourceBadge(source: ex.source),
          const SizedBox(height: 4),
          RevealText(ex.text, style: t.bodyMedium, reduceMotion: context.settings.reduceEffects),
        ],
        const SizedBox(height: 4),
        Text(ar ? 'تنبيه استشاري؛ الحماية في الـ firmware مستقلة.' : 'Advisory only; firmware protection is independent.',
            style: t.bodySmall?.copyWith(fontSize: 11)),
      ]),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.run, required this.ar});
  final TwinRunController run;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final f = run.facts;
    final ex = run.summaryExplanation;
    final plan = run.plan;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        key: const Key('run-summary'),
        padding: const EdgeInsets.all(Space.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (f != null)
            Text(
              ar
                  ? '${f.energyKwh.toStringAsFixed(2)} ك.و.س · ${f.duration.inHours} س ${f.duration.inMinutes % 60} د · ≈ ${f.costEgp.toStringAsFixed(1)} جنيه · البطارية ≈ ${f.endSocPct?.round() ?? '—'} %'
                  : '${f.energyKwh.toStringAsFixed(2)} kWh · ${f.duration.inHours} h ${f.duration.inMinutes % 60} min · ≈ ${f.costEgp.toStringAsFixed(1)} EGP · SoC ≈ ${f.endSocPct?.round() ?? '—'} %',
              style: AppType.mono(p).copyWith(fontSize: 13),
            ),
          const SizedBox(height: 6),
          if (ex == null)
            const TypingIndicator()
          else ...[
            AiSourceBadge(source: ex.source),
            const SizedBox(height: 4),
            RevealText(ex.text, style: t.bodyMedium, reduceMotion: context.settings.reduceEffects),
          ],
          const SizedBox(height: 6),
          Text(ar ? 'حُفظت في الجلسات كجلسة محاكاة (SIMULATED).' : 'Saved to Sessions as SIMULATED.', style: t.bodySmall?.copyWith(fontSize: 11)),
        ]),
      ),
      if (f != null && plan != null) ...[
        const SizedBox(height: Space.sm),
        _CliffMini(plan: plan, sessionKwh: f.energyKwh, ar: ar),
      ],
    ]);
  }
}

/// The 650 kWh cliff for this session (≈, simulated month-to-date).
class _CliffMini extends StatelessWidget {
  const _CliffMini({required this.plan, required this.sessionKwh, required this.ar});
  final RunPlan plan;
  final double sessionKwh;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final c = CliffAnalysis.of(plan.tariff, monthToDateKwh: plan.monthToDateKwh, sessionKwh: sessionKwh);
    // What the same session would cost right below the 650 kWh boundary.
    final at650 = CliffAnalysis.of(plan.tariff, monthToDateKwh: 650 - sessionKwh / 2, sessionKwh: sessionKwh);
    return AppCard(
      key: const Key('run-cliff'),
      padding: const EdgeInsets.all(Space.md),
      borderColor: p.warning.withValues(alpha: 0.5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(ar ? 'شريحة 650 ك.و.س' : 'The 650 kWh cliff', style: t.titleSmall),
        const SizedBox(height: 4),
        Text(
          ar
              ? 'الشهر الآن ≈ ${plan.monthToDateKwh.round()} ك.و.س: هذه الجلسة ≈ ${c.sessionCostEgp.toStringAsFixed(1)} جنيه. نفس الجلسة لو عبرت 650 ك.و.س ≈ ${at650.sessionCostEgp.toStringAsFixed(0)} جنيه لأن الشهر كله يُعاد تسعيره.'
              : 'Month so far ≈ ${plan.monthToDateKwh.round()} kWh: this session ≈ ${c.sessionCostEgp.toStringAsFixed(1)} EGP. The same session crossing 650 kWh ≈ ${at650.sessionCostEgp.toStringAsFixed(0)} EGP, because the whole month is re-priced.',
          style: t.bodySmall,
        ),
      ]),
    );
  }
}

/// Source label helper for other Twin views.
String aiSourceLabel(AiSource s) => s.badge;
