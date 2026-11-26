import 'package:flutter/material.dart';

import '../../core/di/app_scope.dart';
import '../../simulator/virtual_wallbox_service.dart';
import '../assistant/assistant_screen.dart';
import '../demo/demo_screen.dart';
import '../demo/demo_tour_screen.dart';
import '../edge_ai/edge_ai_screen.dart';
import 'simulator_screen.dart';

/// Entry point from the dashboard: opens the virtual wallbox screen when the
/// app runs on the simulator. The screen itself only receives the
/// [VirtualWallboxControl] — it never sees the controller or a physical service.
Future<void> showSimulatorPanel(BuildContext context) async {
  final c = context.wallbox;
  final service = c.service;
  if (service is! VirtualWallboxControl) return;
  final control = service as VirtualWallboxControl;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => SimulatorScreen(
      control: control,
      // A physical wallbox is never attached while the simulator runs, so the
      // physical contactor state is unknown here by construction.
      physicalRelayState: () => null,
      onOpenAssistant: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => AssistantScreen(controller: context.services.assistant),
      )),
      onOpenTour: () => openDemoTour(context),
      onOpenDemo: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DemoScreen(control: control))),
      onOpenEdgeAi: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => EdgeAiScreen(feed: context.anomalyFeed, simulation: true, forecast: context.services.monthlyForecast),
      )),
    ),
  ));
}
