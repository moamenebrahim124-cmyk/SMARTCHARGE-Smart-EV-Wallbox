import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/status_presentation.dart';
import '../charging/start_charging_sheet.dart';
import '../charging/stop_charging_dialog.dart';
import '../shell/app_shell.dart';

/// Primary controls for the current state. Buttons only send requests;
/// the UI changes when the wallbox reports the new state.
class ChargingActions extends StatelessWidget {
  const ChargingActions({super.key, required this.controller, required this.state});

  final WallboxController controller;
  final DisplayState state;

  Future<void> _run(BuildContext context, Future<CommandResult> Function() f) async {
    final r = await f();
    if (!r.ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rejectionMessage(r.rejection!))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ValueListenableBuilder<WallboxCommand?>(
      valueListenable: controller.pendingCommand,
      builder: (context, pending, _) {
        final busy = pending != null;
        Widget spinnerOr(Widget w, WallboxCommand c) => pending == c
            ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.textSecondary))
            : w;

        final Widget child = switch (state) {
          DisplayState.available || DisplayState.completed || DisplayState.readyToCharge => FilledButton.icon(
              key: const ValueKey('start'),
              onPressed: busy ? null : () => showStartChargingSheet(context),
              icon: const Icon(Icons.bolt_rounded),
              label: Text(state == DisplayState.completed ? 'START NEW SESSION' : 'START CHARGING'),
            ),
          DisplayState.rfidRequired || DisplayState.authenticating => OutlinedButton.icon(
              key: const ValueKey('rfid'),
              onPressed: () => showStartChargingSheet(context),
              icon: const Icon(Icons.contactless_rounded),
              label: Text(context.trs('WAITING FOR CARD')),
            ),
          // Stop is the primary action while charging (press-and-hold confirm in
          // the dialog; the ESP32 opens the contactor and reports the result).
          DisplayState.charging => Column(
              key: const ValueKey('charging'),
              children: [
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.md),
                      gradient: LinearGradient(colors: [p.positive, Color.lerp(p.accent, p.positive, 0.4)!]),
                      boxShadow: [BoxShadow(color: p.positive.withValues(alpha: busy ? 0 : 0.28), blurRadius: 18, offset: const Offset(0, 6))],
                    ),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        disabledBackgroundColor: p.surfaceRaised,
                        foregroundColor: p.onAccent,
                        shadowColor: Colors.transparent,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
                      ),
                      onPressed: busy ? null : () => showStopChargingDialog(context, controller),
                      icon: spinnerOr(const Icon(Icons.stop_rounded), WallboxCommand.stopCharging),
                      label: Text(context.trs('STOP CHARGING'), style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                    ),
                  ),
                ),
                const SizedBox(height: Space.xs),
                TextButton.icon(
                  onPressed: busy ? null : () => _run(context, controller.pauseCharging),
                  icon: spinnerOr(const Icon(Icons.pause_rounded, size: 18), WallboxCommand.pauseCharging),
                  label: Text(context.trs('Pause instead')),
                ),
              ],
            ),
          DisplayState.paused => Row(
              key: const ValueKey('paused'),
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: busy ? null : () => _run(context, controller.resumeCharging),
                    icon: spinnerOr(const Icon(Icons.play_arrow_rounded), WallboxCommand.resumeCharging),
                    label: Text(context.trs('RESUME')),
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: p.critical, side: BorderSide(color: p.critical.withValues(alpha: 0.55))),
                    onPressed: busy ? null : () => showStopChargingDialog(context, controller),
                    icon: const Icon(Icons.stop_rounded),
                    label: Text(context.trs('STOP')),
                  ),
                ),
              ],
            ),
          DisplayState.gridOff => FilledButton(
              key: const ValueKey('grid'),
              onPressed: null,
              child: Text(context.trs('EV CHARGING UNAVAILABLE')),
            ),
          DisplayState.fault => OutlinedButton.icon(
              key: const ValueKey('fault'),
              onPressed: () => ShellScope.of(context).value = AppTab.charger,
              icon: const Icon(Icons.monitor_heart_outlined),
              label: Text(context.trs('VIEW DIAGNOSTICS')),
            ),
          DisplayState.connecting || DisplayState.offline || DisplayState.commTimeout => FilledButton(
              key: const ValueKey('offline'),
              onPressed: null,
              child: Text(context.trs('CONTROLS UNAVAILABLE')),
            ),
        };

        return AnimatedSwitcher(
          duration: Motion.base,
          switchInCurve: Motion.standard,
          child: SizedBox(key: child.key, width: double.infinity, child: child),
        );
      },
    );
  }
}
