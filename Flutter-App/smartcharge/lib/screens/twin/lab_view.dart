import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../twin/insights.dart';
import '../../twin/scenario.dart';
import '../../twin/scene_models.dart';
import '../../twin/twin_engine.dart';
import '../../twin/twin_lab.dart';
import '../../twin/twin_run.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/segmented_tabs.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/twin/component_sheet.dart';
import '../../widgets/twin/energy_scene.dart';

const _simColor = Color(0xFFB98BFF);

/// Local clock time for an epoch-ms value (prefixed with the weekday when not today).
String labTime(double ms, {DateTime? now}) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms.round());
  final n = now ?? DateTime.now();
  final today = t.year == n.year && t.month == n.month && t.day == n.day;
  return today ? Fmt.time(t) : '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} ${Fmt.time(t)}';
}

String _dur(double minutes) {
  final m = minutes.round();
  return m >= 60 ? '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m' : '${m}m';
}

class LabView extends StatefulWidget {
  const LabView({super.key, this.onRun});

  /// Switches the Twin screen to the Live view after the plan was handed over.
  final VoidCallback? onRun;

  @override
  State<LabView> createState() => _LabViewState();
}

class _LabViewState extends State<LabView> with SingleTickerProviderStateMixin {
  late final AnimationController _play;

  @override
  void initState() {
    super.initState();
    _play = AnimationController(vsync: this, duration: const Duration(seconds: 6))
      ..addListener(() => context.twinLab.scrubTo(_play.value))
      ..addStatusListener((_) => setState(() {}));
  }

  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-read live measurements whenever the lab comes into view.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_visible) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? context.twinLab.refreshContext() : null);
    _visible = visible;
  }

  @override
  void dispose() {
    _play.dispose();
    super.dispose();
  }

  void _togglePlay(TwinLabState lab) {
    if (_play.isAnimating) {
      _play.stop();
    } else {
      _play.forward(from: lab.scrub >= 0.999 ? 0 : lab.scrub);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final lab = context.twinLab;
    return ListenableBuilder(
      listenable: lab,
      builder: (context, _) {
        final e = lab.evaluation;
        final side = ((MediaQuery.sizeOf(context).width - 600) / 2).clamp(Space.gutter, double.infinity);
        return ListView(
          padding: EdgeInsets.fromLTRB(side, Space.sm, side, Space.huge),
          children: [
            _SceneCard(lab: lab, playing: _play.isAnimating, onPlay: () => _togglePlay(lab)),
            const SizedBox(height: Space.md),
            if (e.ready) _ScrubReadout(lab: lab) else _MissingCard(lab: lab),
            SectionHeader('Plans', trailing: lab.baselineInputs == null ? null : DataBadge(lab.differsFromBaseline ? 'VS BASELINE' : 'BASELINE', color: _pal(context).accent)),
            _Plans(lab: lab),
            SectionHeader(
              'Scenario inputs',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: context.trs('Re-read live measurements'),
                  onPressed: lab.refreshContext,
                  icon: const Icon(Icons.sensors_rounded, size: 20),
                ),
                PopupMenuButton<String>(
                  tooltip: context.trs('Scenario actions'),
                  icon: const Icon(Icons.more_horiz_rounded, size: 20),
                  onSelected: (v) => switch (v) {
                    'pin' => lab.pinBaseline(),
                    'reset' => lab.resetToBaseline(),
                    _ => lab.resetToSaved(),
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'pin', child: Text(context.trs('Set as baseline'))),
                    PopupMenuItem(value: 'reset', enabled: lab.baselineInputs != null, child: Text(context.trs('Reset to baseline'))),
                    PopupMenuItem(value: 'saved', child: Text(context.trs('Reload from vehicle settings'))),
                  ],
                ),
              ]),
            ),
            _Inputs(lab: lab),
            SectionHeader('Insights', trailing: DataBadge('COMPUTED', color: _pal(context).accent, tooltip: context.trs('Derived from your inputs and the deterministic twin — not AI'))),
            for (final i in lab.insights(time: labTime)) _InsightCard(insight: i),
            if (e.sensitivities.isNotEmpty) _SensitivityCard(items: e.sensitivities),
            SectionHeader('AI explanation', trailing: DataBadge('AI', color: Color(0xFF7FB7FF), tooltip: context.trs('Gemini when online, otherwise the on-device Offline AI — both explain the computed results'))),
            _AiCard(lab: lab),
            const SizedBox(height: Space.md),
            _RunCard(lab: lab, onRun: widget.onRun),
            const SizedBox(height: Space.md),
            _ValidateCard(lab: lab),
            const SizedBox(height: Space.lg),
            Text(
              'The Digital Twin is a simulation. It never controls the wallbox, and real charging can differ from these predictions. '
              'Captured ${lab.capturedAt == null ? '—' : Fmt.timeSeconds(lab.capturedAt!)}.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
            ),
          ],
        );
      },
    );
  }
}

AppPalette _pal(BuildContext context) => context.palette;

// ───────────────────────── Scene + timeline ─────────────────────────

class _SceneCard extends StatelessWidget {
  const _SceneCard({required this.lab, required this.playing, required this.onPlay});
  final TwinLabState lab;
  final bool playing;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final (a, b) = lab.span;
    final r = lab.selectedResult;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Column(
      children: [
        AnimatedSwitcher(
          duration: Motion.slow,
          child: EnergyScene(
            key: ValueKey(lab.selected),
            model: labSceneModel(lab),
            onTap: (c) => _inspect(context, lab, c),
          ),
        ),
        const SizedBox(height: Space.sm),
        Row(children: [
          IconButton.filledTonal(
            tooltip: playing ? 'Pause timeline' : 'Play timeline',
            onPressed: !lab.evaluation.ready || reduce ? null : onPlay,
            icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: _simColor,
                thumbColor: _simColor,
                inactiveTrackColor: pal.surfaceRaised,
                overlayShape: SliderComponentShape.noOverlay,
              ),
              child: Semantics(
                label: 'Simulation time ${labTime(lab.scrubTime)}',
                child: Stack(alignment: Alignment.center, children: [
                  // Charging segments of the selected plan under the slider.
                  if (r != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: CustomPaint(painter: _SegmentsPainter(r, a, b, pal.positive.withValues(alpha: 0.35))),
                        ),
                      ),
                    ),
                  Slider(value: lab.scrub, onChanged: lab.evaluation.ready ? lab.scrubTo : null),
                ]),
              ),
            ),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 52),
          child: Row(children: [
            Text(labTime(a), style: AppType.mono(pal).copyWith(fontSize: 10.5)),
            const Spacer(),
            Text('t = ${labTime(lab.scrubTime)}', style: AppType.mono(pal).copyWith(fontSize: 11, color: _simColor)),
            const Spacer(),
            Text(labTime(b), style: AppType.mono(pal).copyWith(fontSize: 10.5)),
          ]),
        ),
      ],
    );
  }

  void _inspect(BuildContext context, TwinLabState lab, SceneComponent c) {
    final e = lab.evaluation;
    final s = lab.inputs;
    final ctx = lab.context;
    final st = lab.scrubState;
    switch (c) {
      case SceneComponent.grid:
        showComponentSheet(context,
            icon: Icons.electrical_services_rounded,
            title: context.trs('Grid & tariff'),
            subtitle: context.trs('Simulation inputs'),
            rows: [
              DetailRow('Tariff type', ctx.tariff == null ? 'None' : 'Tiered (monthly)', quality: ctx.tariff == null ? 'UNAVAILABLE' : 'YOUR INPUT'),
              DetailRow('Rate used', ctx.tariff == null ? '—' : '${ctx.tariff!.pricePerKwh!.toStringAsFixed(2)} EGP/kWh', quality: 'COMPUTED'),
              const DetailRow('Time-of-use prices', 'Not available', quality: 'UNAVAILABLE'),
              const DetailRow('House load', 'Not modelled', quality: 'UNAVAILABLE'),
            ],
            footnote: 'The EgyptERA tariff depends on monthly consumption, not on the hour, so “cheapest hours” cannot be computed. '
                'The marginal rate of your current bracket is used for every slot.');
      case SceneComponent.wallbox:
        showComponentSheet(context,
            icon: Icons.ev_station_rounded,
            title: context.trs('Wallbox (twin)'),
            subtitle: context.trs('Limits applied by the simulation'),
            rows: [
              DetailRow('Current limit', ctx.chargerLimitA == null ? '—' : '${ctx.chargerLimitA!.toStringAsFixed(0)} A',
                  quality: ctx.chargerLimitA == null ? 'UNAVAILABLE' : 'LIVE'),
              DetailRow('Voltage', ctx.voltageV == null ? '—' : '${ctx.voltageV!.toStringAsFixed(1)} V', quality: ctx.voltageV == null ? 'UNAVAILABLE' : 'LIVE'),
              DetailRow(context.trs('Switching'), 'On/off only', quality: 'REAL'),
              const DetailRow('Start charging', 'RFID tap only', quality: 'REAL'),
            ],
            footnote: 'The lab never sends commands to the ESP32, relay or contactor.');
      case SceneComponent.cable:
        showComponentSheet(context,
            icon: Icons.bolt_rounded,
            title: 'Energy flow',
            subtitle: 'At ${labTime(lab.scrubTime)} in the selected plan',
            rows: [
              DetailRow('Power assumed', e.input == null ? '—' : Fmt.kw(e.input!.powerW), quality: _basisQuality(e.powerBasis)),
              DetailRow('Basis', e.powerBasis ?? '—'),
              DetailRow('Uncertainty', e.input == null ? '—' : '±${e.input!.uncertaintyPct.toStringAsFixed(0)} %', quality: 'COMPUTED'),
              DetailRow('Flowing now', st == null ? '—' : (st.charging ? 'Yes' : 'No'), quality: context.trs('SIMULATED')),
              DetailRow('Delivered so far', st == null ? '—' : Fmt.kwh(st.deliveredWh, digits: 2), quality: context.trs('SIMULATED')),
            ]);
      case SceneComponent.vehicle:
        showComponentSheet(context,
            icon: Icons.directions_car_filled_rounded,
            title: context.trs('Vehicle (twin)'),
            subtitle: context.trs('The wallbox has no data link to the car'),
            rows: [
              DetailRow('Capacity', s.capacityKwh == null ? context.trs('Not set') : '${s.capacityKwh!.toStringAsFixed(1)} kWh', quality: s.capacityKwh == null ? 'UNAVAILABLE' : 'YOUR INPUT'),
              DetailRow('Start → target', s.startSocPct == null || s.targetSocPct == null ? '—' : '${s.startSocPct!.round()} % → ${s.targetSocPct!.round()} %',
                  quality: 'YOUR INPUT'),
              DetailRow('Efficiency', '${(s.efficiencyPct ?? assumedChargingEfficiencyPct).round()} %', quality: s.efficiencyPct == null ? 'ESTIMATED' : 'YOUR INPUT'),
              DetailRow('Battery at t', st == null || !e.ready ? '—' : '${socAfter(s, st.deliveredWh).toStringAsFixed(0)} %', quality: 'SIMULATED'),
              DetailRow('Energy at the wall', e.input == null ? '—' : Fmt.kwh(e.input!.targetWh, digits: 2), quality: 'COMPUTED'),
            ]);
    }
  }
}

String _basisQuality(String? b) => switch (b) {
      'MEASURED_REAL' => 'LIVE',
      'MEASURED_UNVERIFIED' => 'UNCALIBRATED',
      'MEASURED_SIMULATED' || 'HISTORY_SIMULATED' => 'SIMULATED',
      'HISTORY' => 'ESTIMATED',
      'USER' => 'YOUR INPUT',
      _ => 'UNAVAILABLE',
    };

class _SegmentsPainter extends CustomPainter {
  _SegmentsPainter(this.r, this.a, this.b, this.color);
  final TwinResult r;
  final double a;
  final double b;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (b <= a) return;
    final paint = Paint()..color = color;
    for (final s in r.segments) {
      final x0 = (s.startMs - a) / (b - a) * size.width;
      final x1 = (s.endMs - a) / (b - a) * size.width;
      canvas.drawRRect(
          RRect.fromLTRBR(x0, size.height / 2 - 5, x1.clamp(x0 + 2, size.width), size.height / 2 + 5, const Radius.circular(3)), paint);
    }
  }

  @override
  bool shouldRepaint(_SegmentsPainter o) => o.r != r || o.a != a || o.b != b || o.color != color;
}

class _ScrubReadout extends StatelessWidget {
  const _ScrubReadout({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final st = lab.scrubState;
    final r = lab.selectedResult;
    final soc = st == null ? null : socAfter(lab.inputs, st.deliveredWh);
    final status = r == null || !r.applicable
        ? 'N/A'
        : r.violations.isNotEmpty
            ? 'Blocked'
            : (r.completionMs != null && lab.scrubTime >= r.completionMs!)
                ? 'Done'
                : (st?.charging ?? false)
                    ? 'Charging'
                    : 'Waiting';
    return Row(children: [
      _Tile('Battery', soc == null ? '—' : '${soc.toStringAsFixed(0)} %'),
      _Tile('Energy', st == null ? '—' : Fmt.kwh(st.deliveredWh, digits: 2)),
      _Tile('Cost', st?.cost == null ? '—' : '${st!.cost!.toStringAsFixed(2)} EGP'),
      _Tile('State', status),
    ].expand((w) => [Expanded(child: w), const SizedBox(width: 6)]).toList()..removeLast());
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(Radii.sm),
        border: Border.all(color: _simColor.withValues(alpha: 0.25)),
      ),
      child: Column(children: [
        FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: AppType.valueSmall(pal).copyWith(fontWeight: FontWeight.w700, fontSize: 15))),
        const SizedBox(height: 2),
        Text('$label · SIM', style: TextStyle(fontSize: 9, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: _simColor.withValues(alpha: 0.9))),
      ]),
    );
  }
}

class _MissingCard extends StatelessWidget {
  const _MissingCard({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final e = lab.evaluation;
    return AppCard(
      borderColor: pal.warning.withValues(alpha: 0.4),
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.tune_rounded, color: pal.warning, size: 18),
          const SizedBox(width: Space.sm),
          Text(context.trs('The twin needs your input'), style: Theme.of(context).textTheme.titleSmall),
        ]),
        const SizedBox(height: 6),
        for (final m in e.missing) Text('• $m', style: Theme.of(context).textTheme.bodySmall),
        for (final x in e.errors) Text('• $x', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: pal.critical)),
        const SizedBox(height: 4),
        Text(context.trs('Missing values are never filled in for you.'), style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11)),
      ]),
    );
  }
}

// ───────────────────────── Plans ─────────────────────────

class _Plans extends StatelessWidget {
  const _Plans({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final cmp = lab.evaluation.comparison;
    if (cmp == null) {
      return Text(context.trs('Plans appear when the scenario is complete.'), style: Theme.of(context).textTheme.bodySmall);
    }
    final base = lab.differsFromBaseline ? lab.baselineEvaluation?.comparison : null;
    return Column(children: [
      IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final s in TwinStrategy.values) ...[
              if (s != TwinStrategy.now) const SizedBox(width: Space.sm),
              Expanded(
                child: _PlanCard(
                  strategy: s,
                  result: cmp.of(s),
                  baseline: base?.of(s),
                  recommended: cmp.recommended == s,
                  selected: lab.selected == s,
                  onTap: cmp.of(s)?.applicable == true ? () => lab.select(s) : null,
                ),
              ),
            ],
          ],
        ),
      ),
      if (cmp.notes.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: Space.sm),
          child: Text(cmp.notes.first, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11)),
        ),
    ]);
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.strategy, required this.result, required this.baseline, required this.recommended, required this.selected, this.onTap});
  final TwinStrategy strategy;
  final TwinResult? result;
  final TwinResult? baseline;
  final bool recommended;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final t = Theme.of(context).textTheme;
    final r = result;
    final ok = r != null && r.feasible;
    final na = r == null || !r.applicable;
    final border = selected ? Color.lerp(pal.accent, pal.positive, 0.5)! : pal.border;
    String? delta;
    if (r?.completionMs != null && baseline?.completionMs != null) {
      final d = (r!.completionMs! - baseline!.completionMs!) / 60000;
      if (d.abs() >= 1) delta = '${d > 0 ? '+' : '−'}${_dur(d.abs())} vs base';
    }
    return Semantics(
      selected: selected,
      button: onTap != null,
      label: '${planName(strategy)} plan',
      child: AnimatedContainer(
        duration: Motion.base,
        curve: Motion.standard,
        decoration: BoxDecoration(
          color: selected ? pal.accent.withValues(alpha: 0.07) : pal.surface,
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: border, width: selected ? 1.5 : 1),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(planName(strategy), style: t.labelMedium?.copyWith(color: pal.textPrimary, fontWeight: FontWeight.w700))),
                  if (recommended) Icon(Icons.star_rounded, size: 14, color: pal.accent),
                ]),
                const SizedBox(height: 6),
                if (na)
                  Text(r == null ? (strategy == TwinStrategy.window ? 'Set a charging window in the inputs to compare.' : '—') : reasonText(r), style: t.bodySmall?.copyWith(fontSize: 10.5), maxLines: 5, overflow: TextOverflow.ellipsis)
                else ...[
                  Text(ok ? labTime(r.completionMs!) : 'Misses', style: AppType.valueSmall(pal).copyWith(fontWeight: FontWeight.w800, color: ok ? pal.textPrimary : pal.critical)),
                  Text(ok ? 'done' : reasonText(r), style: t.bodySmall?.copyWith(fontSize: 10.5), maxLines: 3, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text('${_dur(r.chargingMinutes ?? 0)} charging', style: t.bodySmall?.copyWith(fontSize: 10.5)),
                  Text(r.estimatedCost == null ? 'cost —' : '≈${r.estimatedCost!.toStringAsFixed(2)} ${r.currency}', style: t.bodySmall?.copyWith(fontSize: 10.5)),
                  if (ok && !r.worstCaseFeasible) Text('tight at low power', style: t.bodySmall?.copyWith(fontSize: 10, color: pal.warning)),
                  if (delta != null) Text(delta, style: t.bodySmall?.copyWith(fontSize: 10, color: pal.accent)),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Inputs ─────────────────────────

class _Inputs extends StatelessWidget {
  const _Inputs({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final s = lab.inputs;
    final ctx = lab.context;
    final pal = context.palette;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _NumberInput(
          label: context.trs('Battery capacity'), unit: 'kWh', value: s.capacityKwh, min: 10, max: 150, divisions: 140, digits: 0,
          onChanged: (v) => lab.update((x) => x.copyWith(capacityKwh: () => v)),
        ),
        _NumberInput(
          label: context.trs('Starting battery'), unit: '%', value: s.startSocPct, min: 0, max: 99, divisions: 99, digits: 0,
          onChanged: (v) => lab.update((x) => x.copyWith(startSocPct: () => v)),
        ),
        _NumberInput(
          label: context.trs('Target battery'), unit: '%', value: s.targetSocPct, min: 1, max: 100, divisions: 99, digits: 0,
          onChanged: (v) => lab.update((x) => x.copyWith(targetSocPct: () => v)),
        ),
        _NumberInput(
          label: 'Charging efficiency', unit: '%', value: s.efficiencyPct, min: 70, max: 100, divisions: 30, digits: 0,
          emptyText: '90 % assumed',
          onChanged: (v) => lab.update((x) => x.copyWith(efficiencyPct: () => v)),
        ),
        const SizedBox(height: Space.sm),
        Text(context.trs('Charging power'), style: Theme.of(context).textTheme.labelMedium?.copyWith(color: pal.textSecondary)),
        const SizedBox(height: 6),
        SegmentedTabs<PowerSource>(
          values: PowerSource.values,
          selected: s.powerSource,
          label: (v) => switch (v) { PowerSource.measured => 'Measured', PowerSource.history => 'History', PowerSource.manual => 'Manual' },
          onChanged: (v) => lab.update((x) => x.copyWith(powerSource: v)),
        ),
        const SizedBox(height: 6),
        switch (s.powerSource) {
          PowerSource.measured => _note(context, ctx.measuredPowerW == null
              ? 'No live charging measurement right now.'
              : '${Fmt.kw(ctx.measuredPowerW!)} · ${_basisQuality(ctx.measuredBasis)}'),
          PowerSource.history => _note(context, ctx.historyPowerW == null
              ? 'No completed sessions to average.'
              : '${Fmt.kw(ctx.historyPowerW!)} average of recent sessions · ${_basisQuality(ctx.historyBasis)}'),
          PowerSource.manual => _NumberInput(
              label: context.trs('Vehicle power'), unit: 'kW', value: s.manualPowerKw, min: 1, max: 11, divisions: 100, digits: 1,
              onChanged: (v) => lab.update((x) => x.copyWith(manualPowerKw: () => v)),
            ),
        },
        const Divider(height: Space.xl),
        _TimeToggle(
          label: context.trs('Departure deadline'),
          value: s.departureMin,
          onChanged: (m) => lab.update((x) => x.copyWith(departureMin: () => m)),
        ),
        _WindowToggle(
          window: s.window,
          onChanged: (w) => lab.update((x) => x.copyWith(window: () => w)),
        ),
      ]),
    );
  }

  Widget _note(BuildContext context, String text) => Text(text, style: Theme.of(context).textTheme.bodySmall);
}

/// Slider for a value that may be unset: unset shows "Set" (never a made-up default).
class _NumberInput extends StatelessWidget {
  const _NumberInput({
    required this.label,
    required this.unit,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.digits,
    required this.onChanged,
    this.emptyText = 'Not set',
  });

  final String label;
  final String unit;
  final double? value;
  final double min;
  final double max;
  final int divisions;
  final int digits;
  final String emptyText;
  final ValueChanged<double?> onChanged;

  Future<void> _enter(BuildContext context) async {
    final ctrl = TextEditingController(text: value?.toStringAsFixed(digits) ?? '');
    double? parse() {
      final x = double.tryParse(ctrl.text.replaceAll(',', '.'));
      return x != null && x >= min && x <= max ? x : null;
    }

    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (_) {
            final x = parse();
            if (x != null) Navigator.pop(ctx, x);
          },
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(suffixText: unit, helperText: '${min.toStringAsFixed(0)}–${max.toStringAsFixed(0)} $unit'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final x = parse();
              if (x != null) Navigator.pop(ctx, x);
            },
            child: Text(context.trs('Set')),
          ),
        ],
      ),
    );
    if (v != null) onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text(label, style: t.labelMedium?.copyWith(color: pal.textSecondary))),
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => _enter(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Text(
              value == null ? emptyText : '${value!.toStringAsFixed(digits)} $unit',
              style: value == null ? t.bodySmall?.copyWith(color: pal.accent) : AppType.mono(pal).copyWith(fontSize: 13, color: pal.textPrimary),
            ),
          ),
        ),
        if (value != null)
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Clear $label',
            onPressed: () => onChanged(null),
            icon: Icon(Icons.close_rounded, size: 16, color: pal.textTertiary),
          ),
      ]),
      if (value != null)
        Slider(
          value: value!.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          label: '${value!.toStringAsFixed(digits)} $unit',
          onChanged: onChanged,
        ),
    ]);
  }
}

String _hhmm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

Future<int?> _pickTime(BuildContext context, int? initial) async {
  final r = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: (initial ?? 420) ~/ 60, minute: (initial ?? 420) % 60),
    builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!),
  );
  return r == null ? null : r.hour * 60 + r.minute;
}

class _TimeToggle extends StatelessWidget {
  const _TimeToggle({required this.label, required this.value, required this.onChanged});
  final String label;
  final int? value;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Row(children: [
      Expanded(child: Text(label, style: t.labelMedium)),
      if (value != null)
        TextButton(onPressed: () async => onChanged(await _pickTime(context, value) ?? value), child: Text(_hhmm(value!))),
      Switch(
        value: value != null,
        onChanged: (on) async => onChanged(on ? await _pickTime(context, null) : null),
      ),
    ]);
  }
}

class _WindowToggle extends StatelessWidget {
  const _WindowToggle({required this.window, required this.onChanged});
  final TwinWindow? window;
  final ValueChanged<TwinWindow?> onChanged;

  Future<void> _edit(BuildContext context) async {
    final a = await _pickTime(context, window?.startMin ?? 0);
    if (a == null || !context.mounted) return;
    final b = await _pickTime(context, window?.endMin ?? 360);
    if (b == null || a == b) return;
    onChanged(TwinWindow(a, b));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Row(children: [
      Expanded(child: Text(context.trs('Charging window'), style: t.labelMedium)),
      if (window != null) TextButton(onPressed: () => _edit(context), child: Text('${_hhmm(window!.startMin)}–${_hhmm(window!.endMin)}')),
      Switch(value: window != null, onChanged: (on) => on ? _edit(context) : onChanged(null)),
    ]);
  }
}

// ───────────────────────── Insights ─────────────────────────

class _InsightCard extends StatelessWidget {
  const _InsightCard({required this.insight});
  final Insight insight;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final (icon, color) = switch (insight.kind) {
      InsightKind.preferable => (Icons.workspace_premium_outlined, pal.positive),
      InsightKind.constraint => (Icons.block_rounded, pal.warning),
      InsightKind.uncertainty => (Icons.blur_on_rounded, pal.accent),
      InsightKind.whatIf => (Icons.call_split_rounded, pal.accent),
      InsightKind.measurement => (Icons.sensors_rounded, pal.textSecondary),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: AppCard(
        padding: const EdgeInsets.all(Space.md),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(insight.title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 3),
              Text(insight.body, style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _SensitivityCard extends StatelessWidget {
  const _SensitivityCard({required this.items});
  final List<Sensitivity> items;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final t = Theme.of(context).textTheme;
    final maxAbs = items.map((x) => x.deltaMinutes?.abs() ?? 0).fold<double>(1, (a, b) => b > a ? b : a);
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(context.trs('Which input matters most'), style: t.titleSmall),
        Text(context.trs('Completion shift of the recommended plan for one change at a time.'), style: t.bodySmall?.copyWith(fontSize: 11)),
        const SizedBox(height: Space.sm),
        for (final x in items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              SizedBox(width: 120, child: Text('${x.factor}\n${x.change}', style: t.bodySmall?.copyWith(fontSize: 10.5))),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  final f = x.becomesInfeasible || x.becomesFeasible ? 1.0 : ((x.deltaMinutes?.abs() ?? 0) / maxAbs).clamp(0.0, 1.0);
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: AnimatedContainer(
                      duration: Motion.base,
                      height: 8,
                      width: (box.maxWidth * f).clamp(2, box.maxWidth),
                      decoration: BoxDecoration(
                        color: x.becomesInfeasible ? pal.critical : pal.accent.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(width: Space.sm),
              SizedBox(
                width: 64,
                child: Text(
                  x.becomesInfeasible ? 'misses' : x.becomesFeasible ? 'feasible' : x.deltaMinutes == null ? '—' : '${x.deltaMinutes! >= 0 ? '+' : '−'}${_dur(x.deltaMinutes!.abs())}',
                  textAlign: TextAlign.right,
                  style: AppType.mono(pal).copyWith(fontSize: 11),
                ),
              ),
            ]),
          ),
      ]),
    );
  }
}

// ───────────────────────── AI + validation ─────────────────────────

class _AiCard extends StatelessWidget {
  const _AiCard({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final t = Theme.of(context).textTheme;
    final enabled = lab.evaluation.ready && lab.aiStatus != AiStatus.loading;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          context.trs('The AI explains the computed results above (Gemini when online, otherwise the Offline AI on this phone). It does not change them, and nothing it writes is treated as a command.'),
          style: t.bodySmall?.copyWith(fontSize: 11),
        ),
        const SizedBox(height: Space.sm),
        switch (lab.aiStatus) {
          AiStatus.loading => Row(children: [
              SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: pal.accent)),
              const SizedBox(width: Space.sm),
              Text(context.trs('Thinking…'), style: t.bodySmall),
            ]),
          AiStatus.done => Container(
              padding: const EdgeInsets.all(Space.md),
              decoration: BoxDecoration(
                color: const Color(0xFF7FB7FF).withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(Radii.sm),
                border: Border.all(color: const Color(0xFF7FB7FF).withValues(alpha: 0.3)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (lab.aiSource != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: AiSourceBadge(source: lab.aiSource!)),
                Directionality(
                  textDirection: lab.aiLang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
                  child: RevealText(lab.aiText!, style: t.bodyMedium, reduceMotion: context.settings.reduceEffects),
                ),
                if (lab.aiTools.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Agent checked: ${lab.aiTools.map((x) => x.name).join(', ')}', style: AppType.mono(pal).copyWith(fontSize: 10)),
                  ),
              ]),
            ),
          AiStatus.unavailable || AiStatus.failed => Text(
              '${lab.aiError ?? 'AI unavailable.'} The simulation above is unaffected.',
              style: t.bodySmall?.copyWith(color: lab.aiStatus == AiStatus.failed ? pal.warning : pal.textSecondary),
            ),
          AiStatus.idle => const SizedBox.shrink(),
        },
        const SizedBox(height: Space.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: enabled ? () => lab.explain(time: labTime) : null,
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(context.trs(lab.aiStatus == AiStatus.done ? 'Explain again' : 'Explain this scenario')),
          ),
        ),
      ]),
    );
  }
}

/// "Run in Simulation": hands the Lab scenario to the Live view (virtual wallbox only).
class _RunCard extends StatelessWidget {
  const _RunCard({required this.lab, this.onRun});
  final TwinLabState lab;
  final VoidCallback? onRun;

  @override
  Widget build(BuildContext context) {
    final s = lab.inputs;
    final ready = lab.evaluation.ready && s.capacityKwh != null && s.startSocPct != null && s.targetSocPct != null;
    final run = context.twinRun;
    final powerW = lab.evaluation.input?.powerW ?? 3680;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(context.trs('Run this scenario live on the virtual wallbox: virtual RFID card, contactor, live power, SoC and cost, at up to 600x.'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11)),
        const SizedBox(height: Space.sm),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const Key('lab-run-in-simulation'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF7A3FF2)),
            onPressed: ready && run.available
                ? () {
                    run.prepare(RunPlan(
                      capacityKwh: s.capacityKwh!,
                      startSocPct: s.startSocPct!,
                      targetSocPct: s.targetSocPct!,
                      chargerSettingA: powerW / 230 >= 18 ? 20 : 16,
                      monthToDateKwh: context.cost.snapshot.totalKwh,
                      tariff: context.settings.tariff,
                      label: 'Lab scenario',
                    ));
                    onRun?.call();
                  }
                : null,
            icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
            label: Text(context.trs(run.available ? 'Run in Simulation' : 'Run needs Simulation mode')),
          ),
        ),
      ]),
    );
  }
}

class _ValidateCard extends StatelessWidget {
  const _ValidateCard({required this.lab});
  final TwinLabState lab;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final t = Theme.of(context).textTheme;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.verified_user_outlined, size: 18, color: pal.accent),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(context.trs('Validate on the backend'), style: t.titleSmall)),
        ]),
        const SizedBox(height: 4),
        Text(
          'Sends this scenario to Mission Control. The backend recomputes it authoritatively with its own data and waits for your approval. '
          'It never starts charging — that needs your RFID card.',
          style: t.bodySmall?.copyWith(fontSize: 11),
        ),
        if (lab.validationMessage != null) ...[
          const SizedBox(height: Space.sm),
          Text(lab.validationMessage!, style: t.bodySmall?.copyWith(color: pal.textPrimary)),
        ],
        const SizedBox(height: Space.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            onPressed: lab.evaluation.ready && lab.canUseBackend && !lab.validating ? lab.validateOnBackend : null,
            icon: lab.validating
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.flag_outlined, size: 18),
            label: Text(lab.canUseBackend ? 'Create mission from scenario' : 'Needs Internet pairing'),
          ),
        ),
      ]),
    );
  }
}
