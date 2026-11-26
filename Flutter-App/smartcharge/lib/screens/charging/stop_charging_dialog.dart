import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/animated_value.dart';
import '../../widgets/common/hold_to_confirm_button.dart';
import '../../widgets/common/status_presentation.dart';

/// Deliberate stop: shows what will be ended and requires press-and-hold.
/// The app only *requests* the stop; the ESP32 opens the contactor.
Future<void> showStopChargingDialog(BuildContext context, WallboxController c) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: Colors.black.withValues(alpha: 0.6),
    transitionDuration: Motion.base,
    pageBuilder: (_, _, _) => _StopDialog(controller: c),
    transitionBuilder: (_, a, _, child) {
      final curved = CurvedAnimation(parent: a, curve: Motion.emphasized, reverseCurve: Motion.exit);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(scale: Tween(begin: 0.94, end: 1.0).animate(curved), child: child),
      );
    },
  );
}

class _StopDialog extends StatefulWidget {
  const _StopDialog({required this.controller});
  final WallboxController controller;

  @override
  State<_StopDialog> createState() => _StopDialogState();
}

class _StopDialogState extends State<_StopDialog> {
  bool _sending = false;
  String? _error;

  Future<void> _stop() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    final r = await widget.controller.stopCharging();
    if (!mounted) return;
    if (r.ok) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _sending = false;
        _error = rejectionMessage(r.rejection!);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Material(
            color: p.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl), side: BorderSide(color: p.border)),
            child: Padding(
              padding: const EdgeInsets.all(Space.xxl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.stop_circle_outlined, color: p.critical, size: 32),
                  const SizedBox(height: Space.md),
                  Text(context.trs('Stop charging?'), style: text.headlineSmall, textAlign: TextAlign.center),
                  const SizedBox(height: Space.sm),
                  Text(
                    'The wallbox will open the contactor and end this session.',
                    style: text.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: Space.xl),
                  Container(
                    padding: const EdgeInsets.all(Space.lg),
                    decoration: BoxDecoration(
                      color: p.surfaceSunken,
                      borderRadius: Radii.control,
                      border: Border.all(color: p.border),
                    ),
                    child: ValueListenableBuilder<ChargingSession?>(
                      valueListenable: widget.controller.activeSession,
                      builder: (context, s, _) => Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(context.trs('CURRENT SESSION'), style: AppType.overline(p)),
                                const SizedBox(height: 6),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    AnimatedNumber(
                                      value: s == null ? null : s.energyWh / 1000,
                                      format: (v) => v.toStringAsFixed(2),
                                      style: AppType.valueLarge(p),
                                    ),
                                    const SizedBox(width: 4),
                                    Text('kWh', style: AppType.unit(p)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(context.trs('DURATION'), style: AppType.overline(p)),
                              const SizedBox(height: 6),
                              Text(s == null ? '—' : Fmt.clock(s.duration()), style: AppType.valueSmall(p)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: Space.md),
                    Text(_error!, style: text.bodySmall!.copyWith(color: p.critical), textAlign: TextAlign.center),
                  ],
                  const SizedBox(height: Space.xl),
                  if (_sending)
                    SizedBox(
                      height: 56,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.critical)),
                          const SizedBox(width: Space.md),
                          Text(context.trs('Waiting for wallbox…'), style: text.titleSmall),
                        ],
                      ),
                    )
                  else
                    HoldToConfirmButton(
                      label: context.trs('Hold to stop charging'),
                      icon: Icons.stop_rounded,
                      color: p.critical,
                      onConfirmed: _stop,
                    ),
                  const SizedBox(height: Space.sm),
                  TextButton(
                    onPressed: _sending ? null : () => Navigator.of(context).pop(),
                    style: TextButton.styleFrom(foregroundColor: p.textSecondary, minimumSize: const Size.fromHeight(48)),
                    child: Text(context.trs('CANCEL')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
