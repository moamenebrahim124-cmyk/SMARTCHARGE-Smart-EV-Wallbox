import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';

/// A deliberate action: the user must press and hold until the fill
/// completes. Used for STOP CHARGING so it can't be triggered by accident.
class HoldToConfirmButton extends StatefulWidget {
  const HoldToConfirmButton({
    super.key,
    required this.label,
    required this.onConfirmed,
    required this.color,
    this.holdDuration = const Duration(milliseconds: 1100),
    this.icon,
  });

  final String label;
  final VoidCallback? onConfirmed;
  final Color color;
  final Duration holdDuration;
  final IconData? icon;

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.holdDuration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        HapticFeedback.heavyImpact();
        widget.onConfirmed?.call();
      }
    });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _start() {
    if (widget.onConfirmed == null) return;
    HapticFeedback.lightImpact();
    _c.forward();
  }

  void _cancel() {
    if (_c.status != AnimationStatus.completed) _c.animateBack(0, duration: Motion.fast);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final enabled = widget.onConfirmed != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: '${widget.label}. Press and hold to confirm.',
      onTap: widget.onConfirmed, // accessibility services confirm directly
      child: GestureDetector(
        onTapDown: (_) => _start(),
        onTapUp: (_) => _cancel(),
        onTapCancel: _cancel,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            return Container(
              height: 56,
              decoration: BoxDecoration(
                borderRadius: Radii.control,
                color: widget.color.withValues(alpha: 0.10),
                border: Border.all(color: widget.color.withValues(alpha: enabled ? 0.55 : 0.2)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _c.value,
                    child: ColoredBox(color: widget.color.withValues(alpha: 0.9)),
                  ),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon, size: 18, color: _c.value > 0.5 ? Colors.white : widget.color),
                          const SizedBox(width: Space.sm),
                        ],
                        Text(
                          _c.value > 0 ? 'KEEP HOLDING' : widget.label.toUpperCase(),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2,
                            color: _c.value > 0.5 ? Colors.white : (enabled ? widget.color : p.textTertiary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
