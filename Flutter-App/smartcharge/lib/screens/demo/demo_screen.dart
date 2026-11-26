import 'dart:async';

import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../demo/demo_scenario.dart';
import '../../simulator/virtual_wallbox_service.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../simulator/simulation_banner.dart';

/// One-tap Demo Scenario (Run 5 Phase C) with on-screen captions.
/// Receives only the [VirtualWallboxControl] — never a physical service.
class DemoScreen extends StatefulWidget {
  const DemoScreen({super.key, required this.control, this.tick = const Duration(milliseconds: 250)});
  final VirtualWallboxControl control;
  final Duration tick;

  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  late final DemoScenario _demo = DemoScenario(widget.control);
  Timer? _timer;

  @visibleForTesting
  DemoScenario get demo => _demo;

  void _start() {
    _timer?.cancel();
    _demo.start();
    _timer = Timer.periodic(widget.tick, (_) {
      _demo.tick(widget.tick);
      if (_demo.finished) _timer?.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _demo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Column(children: [
        const SimulationModeBanner(),
        Expanded(
          child: ListenableBuilder(
            listenable: Listenable.merge([_demo, widget.control]),
            builder: (context, _) {
              final s = widget.control.snapshot;
              final m = s.measurements;
              return ListView(
                padding: const EdgeInsets.all(Space.gutter),
                children: [
                  Row(children: [
                    IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.maybePop(context)),
                    Expanded(child: Text(context.trs('Demo scenario'), style: text.headlineSmall)),
                    DataBadge(context.trs('SIMULATED'), color: p.accent),
                  ]),
                  Text('Deterministic (seed 7), 60× time, about ${(DemoScenario.totalSeconds / 60).toStringAsFixed(1)} min. '
                      'Virtual wallbox only — no hardware is controlled.', style: text.bodySmall),
                  const SizedBox(height: Space.md),
                  Row(children: [
                    FilledButton.icon(
                      key: const Key('demo-start'),
                      onPressed: _start,
                      icon: Icon(_demo.running ? Icons.restart_alt_rounded : Icons.play_arrow_rounded),
                      label: Text(_demo.running || _demo.finished ? 'RESTART DEMO' : context.trs('START DEMO')),
                    ),
                    const SizedBox(width: Space.sm),
                    if (_demo.awaitingApproval)
                      FilledButton(
                        key: const Key('demo-approve'),
                        style: FilledButton.styleFrom(backgroundColor: p.positive),
                        onPressed: _demo.approve,
                        child: const Text('APPROVE & RUN IN SIMULATOR'),
                      ),
                  ]),
                  const SizedBox(height: Space.md),
                  AppCard(
                    key: const Key('demo-caption'),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_demo.current?.title ?? (_demo.finished ? 'Demo finished' : context.trs('Ready')), style: text.titleSmall),
                      const SizedBox(height: 6),
                      Text(_demo.caption),
                    ]),
                  ),
                  const SizedBox(height: Space.md),
                  AppCard(
                    child: Text(
                      '${s.state.name.toUpperCase()} · ${m.voltage?.toStringAsFixed(0) ?? '—'} V · '
                      '${m.current?.toStringAsFixed(1) ?? '—'} A · house ${s.houseA.toStringAsFixed(1)} A · '
                      'LM ${s.lmState.name.toUpperCase()} · grid ${s.gridAvailable ? 'ON' : context.trs('OFF')} · '
                      '${((s.sessionEnergyWh ?? 0) / 1000).toStringAsFixed(2)} kWh',
                      key: const Key('demo-live'),
                      style: text.bodySmall,
                    ),
                  ),
                  const SizedBox(height: Space.md),
                  for (var i = 0; i < DemoScenario.steps.length; i++)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        i < _demo.index || _demo.finished
                            ? Icons.check_circle_rounded
                            : (i == _demo.index ? Icons.play_circle_rounded : Icons.radio_button_unchecked_rounded),
                        color: i == _demo.index ? p.accent : null,
                      ),
                      title: Text(DemoScenario.steps[i].title),
                    ),
                  const SizedBox(height: Space.md),
                  Text('Caption log', style: text.titleSmall),
                  for (final c in _demo.captions) Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $c', style: text.bodySmall)),
                ],
              );
            },
          ),
        ),
      ]),
    );
  }
}
