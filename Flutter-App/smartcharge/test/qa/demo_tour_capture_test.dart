// Demo Mode — screenshot sequence of the guided Demo tour + the 3D/2.5D Twin
// during a 600× run and an injected fault (tool, not a regression test).
//
//   flutter test test/qa/demo_tour_capture_test.dart --dart-define=CAPTURE=true \
//       --dart-define=CAPTURE_DIR=../Delivery/screenshots/demo_tour
//
// Rendered by the Flutter engine on the PC (phone size 390×844 @2x, dark
// theme, Arabic + English) with real fonts. Not a phone screen recording.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/core/di/app_scope.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/l10n/l10n.dart';
import 'package:smartcharge/screens/demo/demo_tour_screen.dart';
import 'package:smartcharge/screens/twin/run_view.dart';
import 'package:smartcharge/twin/twin_run.dart';

const _capture = bool.fromEnvironment('CAPTURE');
const _outDir = String.fromEnvironment('CAPTURE_DIR', defaultValue: 'build/demo_tour');

Future<void> _loadFonts() async {
  Future<void> family(String name, List<String> paths) async {
    final l = FontLoader(name);
    for (final p in paths) {
      final f = File(p);
      if (f.existsSync()) l.addFont(Future.value(ByteData.view(Uint8List.fromList(f.readAsBytesSync()).buffer)));
    }
    await l.load();
  }

  const win = 'C:/Windows/Fonts';
  final arial = ['$win/arial.ttf', '$win/arialbd.ttf'];
  await family('Roboto', arial);
  await family('FlutterTest', arial);
  await family('Arial', arial);
  await family('monospace', ['$win/cour.ttf', '$win/courbd.ttf']);
  await family('MaterialIcons', ['D:/src/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf']);
}

void main() {
  testWidgets('capture the demo tour', (tester) async {
    if (!_capture) {
      markTestSkipped('capture tool: run with --dart-define=CAPTURE=true');
      return;
    }
    await tester.runAsync(_loadFonts);
    Directory(_outDir).createSync(recursive: true);
    final report = <String, Object>{};

    for (final lang in [AppLanguage.ar, AppLanguage.en]) {
      SharedPreferences.setMockInitialValues({'language': lang.code, 'themeMode': ThemeMode.dark.index, 'connMode': 0});
      final services = await AppServices.bootstrap();
      await tester.runAsync(services.connect);
      final control = services.twinRun.control()!;
      control.setExternalClock(true); // the capture drives simulated time deterministically
      tester.view.physicalSize = const Size(390, 844) * 2;
      tester.view.devicePixelRatio = 2;
      final nav = GlobalKey<NavigatorState>();
      final shotKey = GlobalKey();
      await tester.pumpWidget(AppScope(
        services: services,
        child: RepaintBoundary(
          key: shotKey,
          child: MaterialApp(
            navigatorKey: nav,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: ThemeMode.dark,
            locale: lang.locale,
            supportedLocales: supportedAppLocales,
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (context, child) => LanguageScope(language: lang, child: child!),
            home: const Scaffold(body: SizedBox()),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));

      var n = 0;
      Future<void> shot(String name) async {
        final errors = <String>[];
        final old = FlutterError.onError;
        FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
        await tester.pump(const Duration(milliseconds: 700));
        FlutterError.onError = old;
        final file = '${lang.code}_${(++n).toString().padLeft(2, '0')}_$name';
        final bytes = await tester.runAsync(() async {
          final boundary = shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 1);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          return data!.buffer.asUint8List();
        });
        File('$_outDir/$file.png').writeAsBytesSync(bytes!);
        report[file] = {
          'layout_errors': errors.where((e) => e.contains('overflow') || e.contains('RenderFlex')).toList(),
          'other_errors': errors.where((e) => !(e.contains('overflow') || e.contains('RenderFlex'))).toList(),
          'simulation_banner': find.byKey(const Key('simulation-mode-banner')).evaluate().isNotEmpty,
          'run_phase': services.twinRun.phase.name,
          'speed': services.twinRun.speed,
        };
      }

      void sim(Duration real) {
        for (var t = Duration.zero; t < real; t += const Duration(milliseconds: 250)) {
          control.advanceExternal(const Duration(milliseconds: 250));
        }
      }

      Future<void> next() async {
        await tester.tap(find.byKey(const Key('tour-next')));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(seconds: 2)); // virtual card step (1.4 s) + AI
      }

      // ── The tour ──
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => DemoTourScreen(initialLang: lang.code)));
      await tester.pump(const Duration(milliseconds: 400));
      sim(const Duration(seconds: 2));
      await shot('tour_1_dashboard');
      await next();
      sim(const Duration(seconds: 2));
      await shot('tour_2_rfid');
      await next();
      await shot('tour_3_goal');
      await next();
      await shot('tour_4_plan_ai');
      await next();
      sim(const Duration(seconds: 6)); // 1 h simulated at 600×
      await shot('tour_5_run_600x');
      await next();
      sim(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      await shot('tour_6_fault_edge_ai');
      await next();
      await shot('tour_7_safety_stop');
      await next();
      await tester.pump(const Duration(seconds: 1));
      await shot('tour_8_summary_cliff');
      await next();
      await shot('tour_9_cannot_do');
      nav.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 400));

      // ── Twin "Live" view: 600× run, then an injected fault ──
      final run = services.twinRun;
      run.reset();
      run.lang = lang.code;
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SafeArea(child: RunView()))));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() => run.start(const RunPlan(capacityKwh: 40, startSocPct: 30, targetSocPct: 80, monthToDateKwh: 560), speed: 600));
      sim(const Duration(seconds: 8));
      await shot('twin_live_600x');
      run.inject(RunEvent.weldedContactor);
      await tester.pump(const Duration(milliseconds: 300));
      sim(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      await shot('twin_live_fault_welded');
      await tester.drag(find.byType(ListView).first, const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 400));
      await shot('twin_live_fault_explained');
      nav.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async => services.wallbox.service?.disconnect());
      services.cost.dispose();
      services.wallbox.dispose();
      await tester.pump(const Duration(seconds: 1));
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    File('$_outDir/capture_report.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));
  });
}
