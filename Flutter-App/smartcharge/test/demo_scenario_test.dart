import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/demo/demo_scenario.dart';
import 'package:smartcharge/egypt/cliff.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/screens/demo/demo_screen.dart';
import 'package:smartcharge/services/wallbox_service.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

/// Run 5 Phase C — the Demo Scenario runs to completion (widget test), is
/// deterministic and restartable, and cannot reach a physical wallbox.
void main() {
  testWidgets('demo scenario runs all 8 steps to completion (with the approval button)', (tester) async {
    final control = VirtualWallboxService();
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: DemoScreen(control: control)));
    expect(find.byKey(const Key('simulation-mode-banner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('demo-start')));
    await tester.pump();

    var approved = false;
    final stepsSeen = <int>{};
    for (var i = 0; i < 4 * (DemoScenario.totalSeconds + 60); i++) {
      await tester.pump(const Duration(milliseconds: 250));
      final st = tester.state(find.byType(DemoScreen));
      // ignore: avoid_dynamic_calls
      final demo = (st as dynamic).demo as DemoScenario;
      if (demo.running) stepsSeen.add(demo.index);
      if (demo.awaitingApproval) {
        expect(find.byKey(const Key('demo-approve')), findsOneWidget, reason: 'execution only after the button');
        await tester.tap(find.byKey(const Key('demo-approve')));
        approved = true;
      }
      if (demo.finished) break;
    }
    expect(approved, isTrue);
    expect(stepsSeen, {0, 1, 2, 3, 4, 5, 6, 7});
    expect(find.text('Demo finished'), findsOneWidget);
    // ignore: avoid_dynamic_calls
    final caps = ((tester.state(find.byType(DemoScreen)) as dynamic).demo as DemoScenario).captions;
    expect(caps.any((c) => c.contains('crosses 650 kWh')), isTrue, reason: 'segment cliff caption');
    expect(caps.any((c) => c.contains('does NOT resume automatically')), isTrue);
    expect(caps.any((c) => c.startsWith('Summary:')), isTrue);
    expect(caps.any((c) => c.startsWith('Twin vs Simulator')), isTrue);
    expect(caps.any((c) => c.contains('NOT flagged')), isTrue);
    expect(caps.any((c) => c.contains('PAUSES charging')), isTrue);
    expect(control.snapshot.gridAvailable, isTrue);
    expect(control.snapshot.contactorClosed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    control.dispose();
  });

  test('demo is deterministic: same captions for two runs (logic driven without UI)', () {
    List<String> run() {
      final c = VirtualWallboxService();
      final d = DemoScenario(c)..start();
      for (var i = 0; i < 4 * (DemoScenario.totalSeconds + 10) && !d.finished; i++) {
        if (d.awaitingApproval) d.approve();
        d.tick(const Duration(milliseconds: 250));
      }
      expect(d.finished, isTrue);
      final cliff = d.facts['cliff']! as CliffAnalysis;
      expect(cliff.boundariesCrossed, contains(650.0));
      c.dispose();
      return d.captions;
    }

    expect(run(), run());
    expect(DemoScenario.totalSeconds, inInclusiveRange(180, 300), reason: '3–5 minutes');
  });

  test('creep step reports what the shipped detector actually does', () {
    final r = DemoScenario.creepFromReplay();
    expect(r.currentAtWarnA.isFinite, isTrue);
    expect(r.currentAtWarnA, lessThan(22.5));
  });

  test('isolation: demo code cannot import a physical path; control is not a PhysicalCommandPort', () {
    final re = RegExp(r'''^\s*import\s+'([^']+)';''', multiLine: true);
    final seen = <String>{};
    final todo = ['lib/demo/demo_scenario.dart', 'lib/screens/demo/demo_screen.dart'];
    while (todo.isNotEmpty) {
      final f = todo.removeLast();
      if (!seen.add(f)) continue;
      for (final m in re.allMatches(File(f).readAsStringSync())) {
        final u = m.group(1)!;
        if (u.startsWith('dart:') || (u.startsWith('package:') && !u.startsWith('package:smartcharge/'))) continue;
        final p = u.startsWith('package:smartcharge/')
            ? 'lib/${u.substring(21)}'
            : File(f).parent.uri.resolve(u).toFilePath(windows: false).replaceAll('\\', '/');
        final i = p.lastIndexOf('lib/');
        todo.add(i < 0 ? p : p.substring(i));
      }
    }
    const forbidden = ['lib/services/esp32/', 'lib/services/cloud/', 'lib/services/physical/', 'lib/core/di/'];
    expect(seen.where((f) => forbidden.any(f.startsWith)), isEmpty);
    expect(VirtualWallboxService() is PhysicalCommandPort, isFalse);
    expect(ChargingStatus.values, isNotEmpty);
  });
}
