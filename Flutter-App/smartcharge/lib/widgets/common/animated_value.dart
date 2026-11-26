import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';

/// Smoothly interpolates a numeric readout between telemetry frames.
/// The previous value is kept by TweenAnimationBuilder, so each new frame
/// animates from wherever the display currently is (no jumps).
class AnimatedNumber extends StatelessWidget {
  const AnimatedNumber({
    super.key,
    required this.value,
    required this.format,
    required this.style,
    this.duration = Motion.value,
    this.placeholder = '—',
    this.textAlign,
  });

  final double? value;
  final String Function(double v) format;
  final TextStyle style;
  final Duration duration;
  final String placeholder;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final v = value;
    if (v == null || v.isNaN) return Text(placeholder, style: style, textAlign: textAlign);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: v),
      duration: duration,
      curve: Motion.standard,
      builder: (context, x, _) => Text(format(x), style: style, textAlign: textAlign, maxLines: 1, softWrap: false),
    );
  }
}
