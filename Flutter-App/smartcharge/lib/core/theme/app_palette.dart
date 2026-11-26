import 'package:flutter/material.dart';

/// Semantic color tokens for SmartCharge.
///
/// Rules of use:
/// * [accent] (electric cyan) is the brand/interaction color.
/// * [positive] is reserved for healthy / charging states.
/// * [warning] and [critical] are reserved for warnings and faults.
/// * Never use state colors decoratively.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSunken,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.accentMuted,
    required this.onAccent,
    required this.positive,
    required this.warning,
    required this.critical,
    required this.neutral,
    required this.chartGrid,
    required this.glow,
  });

  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSunken;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color accent;
  final Color accentMuted;
  final Color onAccent;
  final Color positive;
  final Color warning;
  final Color critical;
  final Color neutral;
  final Color chartGrid;
  final Color glow;

  static const dark = AppPalette(
    background: Color(0xFF06080B),
    surface: Color(0xFF0D1116),
    surfaceRaised: Color(0xFF141A21),
    surfaceSunken: Color(0xFF090C10),
    border: Color(0xFF1C242E),
    borderStrong: Color(0xFF2A3542),
    textPrimary: Color(0xFFF2F5F8),
    textSecondary: Color(0xFF9AA6B4),
    textTertiary: Color(0xFF5F6B79),
    accent: Color(0xFF2EC8F0),
    accentMuted: Color(0xFF113845),
    onAccent: Color(0xFF02141A),
    positive: Color(0xFF34D399),
    warning: Color(0xFFF5A524),
    critical: Color(0xFFF2555A),
    neutral: Color(0xFF7C8A9A),
    chartGrid: Color(0xFF18202A),
    glow: Color(0xFF2EC8F0),
  );

  static const light = AppPalette(
    background: Color(0xFFF3F5F8),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFF8FAFC),
    surfaceSunken: Color(0xFFE9EDF2),
    border: Color(0xFFDDE3EA),
    borderStrong: Color(0xFFC5CED8),
    textPrimary: Color(0xFF0B1118),
    textSecondary: Color(0xFF4A5663),
    textTertiary: Color(0xFF7D8894),
    accent: Color(0xFF0A9CC7),
    accentMuted: Color(0xFFD7F1F9),
    onAccent: Color(0xFFFFFFFF),
    positive: Color(0xFF0E9F6E),
    warning: Color(0xFFC77A00),
    critical: Color(0xFFD6363C),
    neutral: Color(0xFF66737F),
    chartGrid: Color(0xFFE6EBF0),
    glow: Color(0xFF0A9CC7),
  );

  @override
  AppPalette copyWith({
    Color? background,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSunken,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? accent,
    Color? accentMuted,
    Color? onAccent,
    Color? positive,
    Color? warning,
    Color? critical,
    Color? neutral,
    Color? chartGrid,
    Color? glow,
  }) {
    return AppPalette(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      surfaceSunken: surfaceSunken ?? this.surfaceSunken,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      accent: accent ?? this.accent,
      accentMuted: accentMuted ?? this.accentMuted,
      onAccent: onAccent ?? this.onAccent,
      positive: positive ?? this.positive,
      warning: warning ?? this.warning,
      critical: critical ?? this.critical,
      neutral: neutral ?? this.neutral,
      chartGrid: chartGrid ?? this.chartGrid,
      glow: glow ?? this.glow,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppPalette(
      background: l(background, other.background),
      surface: l(surface, other.surface),
      surfaceRaised: l(surfaceRaised, other.surfaceRaised),
      surfaceSunken: l(surfaceSunken, other.surfaceSunken),
      border: l(border, other.border),
      borderStrong: l(borderStrong, other.borderStrong),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textTertiary: l(textTertiary, other.textTertiary),
      accent: l(accent, other.accent),
      accentMuted: l(accentMuted, other.accentMuted),
      onAccent: l(onAccent, other.onAccent),
      positive: l(positive, other.positive),
      warning: l(warning, other.warning),
      critical: l(critical, other.critical),
      neutral: l(neutral, other.neutral),
      chartGrid: l(chartGrid, other.chartGrid),
      glow: l(glow, other.glow),
    );
  }
}

extension AppPaletteContext on BuildContext {
  AppPalette get palette => Theme.of(this).extension<AppPalette>()!;
}
