import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';

/// Standard content surface: near-black panel, hairline border, soft radius.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(Space.lg),
    this.onTap,
    this.borderColor,
    this.color,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? borderColor;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final content = Padding(padding: padding, child: child);
    return Semantics(
      label: semanticLabel,
      button: onTap != null,
      container: true,
      child: AnimatedContainer(
        duration: Motion.base,
        curve: Motion.standard,
        decoration: BoxDecoration(
          color: color ?? p.surface,
          borderRadius: Radii.card,
          border: Border.all(color: borderColor ?? p.border),
        ),
        child: onTap == null
            ? content
            : Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: Radii.card,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
                  child: content,
                ),
              ),
      ),
    );
  }
}

/// Small uppercase section label with optional trailing action.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing, this.padding = const EdgeInsets.fromLTRB(4, Space.xxl, 4, Space.md)});

  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(context.trs(title).toUpperCase(), style: AppType.overline(context.palette)),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Label + value + unit, the basic atom for technical readouts.
class ValueUnit extends StatelessWidget {
  const ValueUnit({super.key, required this.value, required this.unit, this.style, this.unitStyle, this.gap = 4});

  final String value;
  final String unit;
  final TextStyle? style;
  final TextStyle? unitStyle;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: value, style: style ?? AppType.valueMedium(p)),
        TextSpan(text: unit.isEmpty ? '' : ' $unit', style: unitStyle ?? AppType.unit(p)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.fade,
      softWrap: false,
    );
  }
}

/// Subtle scale-down press feedback for custom tappables.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, required this.onTap, this.semanticLabel});

  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                widget.onTap!();
              }
            : null,
        child: AnimatedScale(
          scale: _down ? 0.97 : 1,
          duration: Motion.instant,
          curve: Motion.standard,
          child: widget.child,
        ),
      ),
    );
  }
}
