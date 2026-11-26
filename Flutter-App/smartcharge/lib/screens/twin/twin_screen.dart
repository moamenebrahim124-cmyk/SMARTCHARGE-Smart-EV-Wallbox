import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../comparison/comparison_view.dart';
import '../../comparison/twin_sim_comparison.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/tokens.dart';
import '../../simulator/virtual_wallbox_service.dart';
import '../../widgets/common/segmented_tabs.dart';
import '../mission_control/mission_control_screen.dart';
import 'lab_view.dart';
import 'planner_view.dart';
import 'run_view.dart';

enum TwinSection { run, lab, planner, missions, sim }

/// Twin tab — EV Digital Twin. Three areas: the What-If Lab (manual
/// simulation, always labelled), the Planner (goal by chat → backend twin
/// scenarios → approval) and Missions (AI Mission Control: approvals, agent,
/// diagnosis, audit).
class TwinScreen extends StatefulWidget {
  const TwinScreen({super.key});

  @override
  State<TwinScreen> createState() => _TwinScreenState();
}

class _TwinScreenState extends State<TwinScreen> {
  TwinSection _section = TwinSection.run;
  VirtualWallboxControl? _sim;

  @override
  Widget build(BuildContext context) {
    final wallbox = context.wallbox;
    return ListenableBuilder(listenable: wallbox, builder: (context, _) {
      final svc = wallbox.service;
      _sim = svc is VirtualWallboxControl ? svc as VirtualWallboxControl : null;
      if (_sim == null && _section == TwinSection.sim) _section = TwinSection.lab;
      return _build(context);
    });
  }

  Widget _build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.md, Space.gutter, Space.sm),
            child: LayoutBuilder(builder: (context, box) {
              final title = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.trs('Digital Twin'), style: Theme.of(context).textTheme.titleMedium),
                  Text(context.trs('Charging simulations and missions'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              );
              final tabs = SegmentedTabs<TwinSection>(
                // "Sim" (Twin vs virtual wallbox) only while the simulator runs.
                values: [for (final s in TwinSection.values) if (s != TwinSection.sim || _sim != null) s],
                selected: _section,
                label: (s) => switch (s) {
                  TwinSection.run => context.trs('Live'),
                  TwinSection.lab => context.trs('Lab'),
                  TwinSection.planner => context.trs('Planner'),
                  TwinSection.missions => context.trs('Missions'),
                  TwinSection.sim => context.trs('Sim'),
                },
                onChanged: (s) => setState(() => _section = s),
              );
              // Side by side on wider phones, stacked on narrow ones (no clipping).
              return box.maxWidth >= 440
                  ? Row(children: [Expanded(child: title), SizedBox(width: _sim != null ? 360 : 310, child: tabs)])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [title, const SizedBox(height: Space.sm), tabs]);
            }),
          ),
          Expanded(
            child: IndexedStack(
              index: _section.index,
              children: [
                // Hidden sections stop animating and polling.
                TickerMode(enabled: _section == TwinSection.run, child: const RunView()),
                TickerMode(enabled: _section == TwinSection.lab, child: LabView(onRun: () => setState(() => _section = TwinSection.run))),
                TickerMode(
                  enabled: _section == TwinSection.planner,
                  child: PlannerView(
                    onOpenLab: () => setState(() => _section = TwinSection.lab),
                    onRun: () => setState(() => _section = TwinSection.run),
                  ),
                ),
                TickerMode(
                  enabled: _section == TwinSection.missions,
                  child: MediaQuery.removePadding(context: context, removeTop: true, child: const MissionControlScreen()),
                ),
                _sim == null ? const SizedBox.shrink() : _SimCompareView(control: _sim!),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Twin prediction vs the running (or last) virtual-wallbox session.
class _SimCompareView extends StatelessWidget {
  const _SimCompareView({required this.control});
  final VirtualWallboxControl control;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: control,
      builder: (context, _) {
        final sum = control.summary();
        return ListView(
          padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.huge),
          children: [
            if (sum == null)
              Text(context.trs('No simulated session yet. Open the Simulator (Charging tab → flask icon) and start one.'),
                  style: Theme.of(context).textTheme.bodySmall)
            else
              TwinSimComparisonCard(comparison: compareTwinAndSim(sum)),
          ],
        );
      },
    );
  }
}
