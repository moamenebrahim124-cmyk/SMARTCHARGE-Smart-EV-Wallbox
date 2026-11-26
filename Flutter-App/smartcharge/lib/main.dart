import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/di/app_scope.dart';

/// Test builds (--dart-define=E2E_SEMANTICS=true) keep the accessibility tree
/// permanently enabled so UI automation (uiautomator) can read the screen.
const _e2eSemantics = bool.fromEnvironment('E2E_SEMANTICS');
// Held for the app's lifetime; disposing it would turn semantics off again.
// ignore: unused_element
SemanticsHandle? _semanticsHandle;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (_e2eSemantics) _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final services = await AppServices.bootstrap();
  runApp(AppScope(services: services, child: const SmartChargeApp()));
}
