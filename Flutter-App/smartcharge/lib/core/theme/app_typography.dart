import 'package:flutter/material.dart';

import 'app_palette.dart';

/// Type scale. Numeric styles use tabular figures so live values never jitter.
abstract final class AppType {
  static const _tabular = [FontFeature.tabularFigures()];

  static TextTheme textTheme(AppPalette p) {
    return TextTheme(
      displayLarge: TextStyle(fontSize: 56, fontWeight: FontWeight.w300, letterSpacing: -2, height: 1.0, color: p.textPrimary),
      displayMedium: TextStyle(fontSize: 40, fontWeight: FontWeight.w300, letterSpacing: -1.2, height: 1.05, color: p.textPrimary),
      headlineMedium: TextStyle(fontSize: 26, fontWeight: FontWeight.w600, letterSpacing: -0.5, height: 1.15, color: p.textPrimary),
      headlineSmall: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3, height: 1.2, color: p.textPrimary),
      titleLarge: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, letterSpacing: -0.2, height: 1.25, color: p.textPrimary),
      titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, letterSpacing: -0.1, height: 1.3, color: p.textPrimary),
      titleSmall: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.3, color: p.textPrimary),
      bodyLarge: TextStyle(fontSize: 16, fontWeight: FontWeight.w400, height: 1.45, color: p.textPrimary),
      bodyMedium: TextStyle(fontSize: 14, fontWeight: FontWeight.w400, height: 1.45, color: p.textSecondary),
      bodySmall: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w400, height: 1.4, color: p.textSecondary),
      labelLarge: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: p.textPrimary),
      labelMedium: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 1.1, color: p.textSecondary),
      labelSmall: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: 1.3, color: p.textTertiary),
    );
  }

  /// Hero numeric value (e.g. charging power).
  static TextStyle heroValue(AppPalette p) => TextStyle(
        fontSize: 60,
        fontWeight: FontWeight.w300,
        letterSpacing: -2.5,
        height: 1.0,
        color: p.textPrimary,
        fontFeatures: _tabular,
      );

  /// Large measurement value.
  static TextStyle valueLarge(AppPalette p) => TextStyle(
        fontSize: 30,
        fontWeight: FontWeight.w400,
        letterSpacing: -1,
        height: 1.0,
        color: p.textPrimary,
        fontFeatures: _tabular,
      );

  /// Secondary measurement value.
  static TextStyle valueMedium(AppPalette p) => TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w400,
        letterSpacing: -0.6,
        height: 1.0,
        color: p.textPrimary,
        fontFeatures: _tabular,
      );

  static TextStyle valueSmall(AppPalette p) => TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.2,
        height: 1.1,
        color: p.textPrimary,
        fontFeatures: _tabular,
      );

  static TextStyle unit(AppPalette p) => TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.2,
        color: p.textSecondary,
      );

  /// Uppercase technical caption ("VOLTAGE · RMS").
  static TextStyle overline(AppPalette p) => TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.6,
        color: p.textTertiary,
      );

  static TextStyle mono(AppPalette p) => TextStyle(
        fontSize: 12,
        fontFamily: 'monospace',
        fontWeight: FontWeight.w500,
        color: p.textSecondary,
        fontFeatures: _tabular,
      );
}
