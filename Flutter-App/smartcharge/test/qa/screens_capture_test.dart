// Run 5 Phase B — visual QA capture (tool, not a regression test).
//
//   flutter test test/qa/screens_capture_test.dart --dart-define=CAPTURE=true \
//       --dart-define=CAPTURE_DIR=../Edge\ AI/screenshots/after
//
// Renders every main screen in Arabic (RTL) and English, phone (390×844) and
// tablet (820×1180), light and dark, with real fonts (Windows Arial for Latin +
// Arabic, Material Icons from the Flutter SDK), writes PNGs and qa_report.json:
// layout overflow errors, simulation banner presence, provenance badges seen,
// and — in Arabic — text that is still English (missing translations).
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
import 'package:smartcharge/screens/demo/demo_screen.dart';
import 'package:smartcharge/screens/edge_ai/edge_ai_screen.dart';
import 'package:smartcharge/screens/egypt/bill_check_screen.dart';
import 'package:smartcharge/screens/egypt/household_profile_screen.dart';
import 'package:smartcharge/screens/settings/about_screen.dart';
import 'package:smartcharge/screens/settings/calibration_screen.dart';
import 'package:smartcharge/screens/settings/connection_screen.dart';
import 'package:smartcharge/screens/settings/tariff_screen.dart';
import 'package:smartcharge/screens/shell/app_shell.dart';
import 'package:smartcharge/screens/simulator/simulator_screen.dart';
import 'package:smartcharge/simulator/virtual_wallbox_service.dart';

const _capture = bool.fromEnvironment('CAPTURE');
const _outDir = String.fromEnvironment('CAPTURE_DIR', defaultValue: 'build/qa_screenshots');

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
  // Default family of the test engine (styles without a fontFamily); on a phone this is the
  // system font with Arabic fallback, here Arial stands in for it.
  await family('FlutterTest', arial);
  await family('Arial', arial);
  await family('monospace', ['$win/cour.ttf', '$win/courbd.ttf']);
  await family('MaterialIcons', ['D:/src/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf']);
}

final _arabic = RegExp(r'[\u0600-\u06FF]');
final _latinWord = RegExp(r'[A-Za-z]{3,}');

void main() {
  testWidgets('capture all screens', (tester) async {
    if (!_capture) {
      markTestSkipped('visual QA capture tool: run with --dart-define=CAPTURE=true');
      return;
    }
    await tester.runAsync(_loadFonts);
    final report = <String, Object>{};
    Directory(_outDir).createSync(recursive: true);

    const sizes = {'phone': Size(390, 844), 'tablet': Size(820, 1180)};
    for (final lang in AppLanguage.values) {
      for (final dark in [false, true]) {
        for (final size in sizes.entries) {
          SharedPreferences.setMockInitialValues({
            'language': lang.code,
            'themeMode': (dark ? ThemeMode.dark : ThemeMode.light).index,
            'connMode': 0, // simulator
          });
          final services = await AppServices.bootstrap();
          // Attach the virtual wallbox like the splash screen does (the connect() delay runs in real time).
          await tester.runAsync(services.connect);
          tester.view.physicalSize = size.value * 2;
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
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                locale: lang.locale,
                supportedLocales: supportedAppLocales,
                localizationsDelegates: const [
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                builder: (context, child) => LanguageScope(language: lang, child: child!),
                home: const AppShell(),
              ),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 500));

          Future<void> shot(String screen) async {
            final errors = <String>[];
            final old = FlutterError.onError;
            FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
            await tester.pump(const Duration(milliseconds: 600));
            FlutterError.onError = old;
            final texts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? t.textSpan?.toPlainText() ?? '').where((s) => s.isNotEmpty).toList();
            final untranslated = lang == AppLanguage.ar
                ? texts.where((s) => !_arabic.hasMatch(s) && _latinWord.hasMatch(s) && !s.contains('SIMULATION MODE')).toSet().toList()
                : <String>[];
            final name = '${lang.code}_${dark ? 'dark' : 'light'}_${size.key}_$screen';
            final bytes = await tester.runAsync(() async {
              final boundary = shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
              final img = await boundary.toImage(pixelRatio: 1);
              final data = await img.toByteData(format: ui.ImageByteFormat.png);
              return data!.buffer.asUint8List();
            });
            File('$_outDir/$name.png').writeAsBytesSync(bytes!);
            final all = texts.join(' | ');
            report[name] = {
              'layout_errors': errors.where((e) => e.contains('overflow') || e.contains('RenderFlex')).toList(),
              'other_errors': errors.where((e) => !(e.contains('overflow') || e.contains('RenderFlex'))).toList(),
              'simulation_banner': find.byKey(const Key('simulation-mode-banner')).evaluate().isNotEmpty,
              'badges': [
                for (final b in ['SIMULATED', 'ESTIMATE', 'UNCALIBRATED', 'DEFAULT — NOT USER DATA', 'قيمة افتراضية', 'محاكاة', 'تقدير', '≈ Approx.', 'تقريباً'])
                  if (all.contains(b)) b,
              ],
              'untranslated_count': untranslated.length,
              'untranslated_sample': untranslated.take(12).toList(),
              'untranslated_all': untranslated.toList(),
            };
          }

          Future<void> page(String name, WidgetBuilder b) async {
            nav.currentState!.push(MaterialPageRoute<void>(builder: b));
            await tester.pump(const Duration(milliseconds: 400));
            await shot(name);
            nav.currentState!.pop();
            await tester.pump(const Duration(milliseconds: 400));
          }

          for (final tab in AppTab.values) {
            final f = find.byWidgetPredicate((w) => w is Icon && (w.icon == tab.icon || w.icon == tab.activeIcon));
            if (f.evaluate().isNotEmpty) await tester.tap(f.last, warnIfMissed: false);
            await tester.pump(const Duration(milliseconds: 400));
            await shot('tab_${tab.name}');
          }
          final control = services.wallbox.service as VirtualWallboxControl;
          await page('simulator', (_) => SimulatorScreen(control: control, physicalRelayState: () => null));
          await page('demo', (_) => DemoScreen(control: control));
          await page('edge_ai', (_) => EdgeAiScreen(feed: services.anomalyFeed, simulation: true, forecast: services.monthlyForecast));
          await page('household_profile', (_) => HouseholdProfileScreen(settings: services.settings));
          await page('bill_check', (_) => BillCheckScreen(settings: services.settings));
          await page('calibration', (_) => const CalibrationScreen(ctModel: null, currentCalibrated: false, simulation: true));
          await page('tariff', (_) => const TariffScreen());
          await page('connection', (_) => const ConnectionScreen());
          await page('about', (_) => const AboutScreen(projectInfo: true));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() async => services.wallbox.service?.disconnect());
          services.cost.dispose();
          services.wallbox.dispose();
          await tester.pump(const Duration(seconds: 1));
        }
      }
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    File('$_outDir/qa_report.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));
  });
}
