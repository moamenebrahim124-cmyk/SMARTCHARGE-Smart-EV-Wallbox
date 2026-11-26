import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../common/animated_value.dart';

/// Instrument-style readout: quantity, qualifier, value and a scale showing
/// where the value sits relative to its normal operating band.
class MeasurementTile extends StatelessWidget {
  const MeasurementTile({
    super.key,
    required this.label,
    required this.value,
    required this.unit,
    required this.digits,
    required this.scaleMin,
    required this.scaleMax,
    this.qualifier,
    this.bandLow,
    this.bandHigh,
    this.scaleLabels,
    this.unavailableText = 'No reading',
  });

  final String label;
  final String? qualifier;
  final double? value;
  final String unit;
  final int digits;
  final double scaleMin;
  final double scaleMax;
  final double? bandLow;
  final double? bandHigh;
  final (String, String)? scaleLabels;
  final String unavailableText;

  bool get _outOfBand {
    final v = value;
    if (v == null) return false;
    return (bandLow != null && v < bandLow!) || (bandHigh != null && v > bandHigh!);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final valueText = value == null ? '—' : value!.toStringAsFixed(digits);
    return Semantics(
      label: '$label${qualifier != null ? ' $qualifier' : ''}: '
          '${value == null ? unavailableText : '$valueText $unit'}${_outOfBand ? ', outside normal range' : ''}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, Space.md),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: Radii.card,
          border: Border.all(color: _outOfBand ? p.warning.withValues(alpha: 0.5) : p.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(context.trs(label).toUpperCase(), style: AppType.overline(p), maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                if (qualifier != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: p.borderStrong),
                    ),
                    child: Text(qualifier!, style: AppType.overline(p).copyWith(fontSize: 8.5, letterSpacing: 0.8)),
                  ),
                ],
                if (_outOfBand) ...[
                  const Spacer(),
                  Icon(Icons.warning_amber_rounded, size: 14, color: p.warning),
                ],
              ],
            ),
            const SizedBox(height: Space.md),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  AnimatedNumber(
                    value: value,
                    format: (v) => v.toStringAsFixed(digits),
                    style: AppType.valueMedium(p).copyWith(color: value == null ? p.textTertiary : p.textPrimary),
                  ),
                  const SizedBox(width: 4),
                  Text(unit, style: AppType.unit(p)),
                ],
              ),
            ),
            const SizedBox(height: Space.md),
            _Scale(
              value: value,
              min: scaleMin,
              max: scaleMax,
              bandLow: bandLow,
              bandHigh: bandHigh,
              warn: _outOfBand,
            ),
            if (scaleLabels != null) ...[
              const SizedBox(height: 5),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(scaleLabels!.$1, style: AppType.overline(p).copyWith(fontSize: 9, letterSpacing: 0.4)),
                  Text(scaleLabels!.$2, style: AppType.overline(p).copyWith(fontSize: 9, letterSpacing: 0.4)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Scale extends StatelessWidget {
  const _Scale({required this.value, required this.min, required this.max, this.bandLow, this.bandHigh, required this.warn});

  final double? value;
  final double min;
  final double max;
  final double? bandLow;
  final double? bandHigh;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    double norm(double v) => ((v - min) / (max - min)).clamp(0.0, 1.0);
    return SizedBox(
      height: 10,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: value == null ? -1 : norm(value!)),
        duration: Motion.value,
        curve: Motion.standard,
        builder: (context, x, _) => CustomPaint(
          size: const Size(double.infinity, 10),
          painter: _ScalePainter(
            x: value == null ? null : x,
            bandLo: bandLow == null ? 0 : norm(bandLow!),
            bandHi: bandHigh == null ? 1 : norm(bandHigh!),
            track: p.surfaceSunken,
            band: p.borderStrong,
            marker: warn ? p.warning : p.accent,
          ),
        ),
      ),
    );
  }
}

class _ScalePainter extends CustomPainter {
  _ScalePainter({required this.x, required this.bandLo, required this.bandHi, required this.track, required this.band, required this.marker});

  final double? x;
  final double bandLo;
  final double bandHi;
  final Color track;
  final Color band;
  final Color marker;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    const h = 3.0;
    final r = const Radius.circular(2);
    canvas.drawRRect(RRect.fromLTRBR(0, y - h / 2, size.width, y + h / 2, r), Paint()..color = track);
    canvas.drawRRect(
      RRect.fromLTRBR(size.width * bandLo, y - h / 2, size.width * bandHi, y + h / 2, r),
      Paint()..color = band,
    );
    final v = x;
    if (v == null || v < 0) return;
    final px = size.width * v;
    canvas.drawRRect(RRect.fromLTRBR(0, y - h / 2, px, y + h / 2, r), Paint()..color = marker.withValues(alpha: 0.35));
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(px, y), width: 3, height: size.height), const Radius.circular(1.5)),
      Paint()..color = marker,
    );
  }

  @override
  bool shouldRepaint(_ScalePainter o) => o.x != x || o.marker != marker || o.band != band || o.track != track;
}
