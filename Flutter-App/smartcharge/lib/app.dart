import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/constants/brand.dart';
import 'core/di/app_scope.dart';
import 'core/theme/app_theme.dart';
import 'l10n/l10n.dart';
import 'screens/splash/splash_screen.dart';

class SmartChargeApp extends StatelessWidget {
  const SmartChargeApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        title: Brand.displayName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: settings.themeMode,
        themeAnimationDuration: const Duration(milliseconds: 350),
        // Run 4: Arabic (Egypt) default with RTL, English selectable.
        locale: settings.language.locale,
        supportedLocales: supportedAppLocales,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (context, child) => LanguageScope(language: settings.language, child: child ?? const SizedBox.shrink()),
        home: const SplashScreen(),
      ),
    );
  }
}
