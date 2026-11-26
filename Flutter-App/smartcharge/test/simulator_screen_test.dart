import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/screens/simulator/simulation_banner.dart';
import 'package:smartcharge/screens/simulator/simulator_screen.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

void main() {
  testWidgets('Simulator screen: banner, three relay values, SIMULATED telemetry, twin comparison, presets', (tester) async {
    tester.view
      ..physicalSize = const Size(1080, 9000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final svc = VirtualWallboxService(config: const SimConfig(houseProfile: HouseProfile.quiet));
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: SimulatorScreen(control: svc)));

    expect(find.text(SimulationModeBanner.text), findsOneWidget);
    expect(find.text('IDLE'), findsOneWidget);
    expect(find.text('nothing requested'), findsOneWidget);
    expect(find.text('OPEN'), findsOneWidget);
    expect(find.text('unknown — not controlled by Simulator'), findsOneWidget);
    expect(find.text('Start a session to compare the Twin prediction with the simulation.'), findsOneWidget);

    svc.quickStart();
    svc.engine.advanceSim(const Duration(minutes: 20));
    svc.setSpeed(10); // notifies
    await tester.pump();
    expect(find.text('CHARGING'), findsOneWidget);
    expect(find.text('ON'), findsOneWidget); // requested (virtual)
    expect(find.text('CLOSED'), findsOneWidget); // simulated contactor
    expect(find.text('unknown — not controlled by Simulator'), findsOneWidget); // physical: never claimed
    expect(find.text('SIMULATED'), findsWidgets);
    expect(find.byKey(const Key('twin-sim-comparison')), findsOneWidget);
    expect(find.text('WHY IT DIFFERS'), findsOneWidget);

    await tester.tap(find.byKey(const Key('preset-housePeak')));
    await tester.pump();
    expect(find.text('Preset: ${SimPreset.housePeak.label}'), findsOneWidget);
    expect(find.text('CHARGING'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sim-reset')));
    await tester.pump();
    expect(find.text('IDLE'), findsOneWidget);
    await svc.dispose();
  });
}
