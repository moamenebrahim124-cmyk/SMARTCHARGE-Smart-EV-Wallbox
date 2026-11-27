import 'dart:async';

import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'package:flutter/services.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';
import '../../widgets/common/status_presentation.dart';
import '../../widgets/rfid_animation/rfid_visual.dart';

Future<void> showStartChargingSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const StartChargingSheet(),
  );
}

enum _Step { preparingReader, waitingCard, verifying, verified, preparing, safetyCheck, starting, started, denied, readerError, failed }

/// Guided start: RFID authentication → wallbox-reported system check →
/// START command → wait for the ESP32 to confirm the contactor closed.
/// Every step reflects real wallbox state; nothing is assumed.
class StartChargingSheet extends StatefulWidget {
  const StartChargingSheet({super.key});

  @override
  State<StartChargingSheet> createState() => _StartChargingSheetState();
}

class _StartChargingSheetState extends State<StartChargingSheet> {
  /// Without a START press the flow (and the wallbox authorization) is
  /// cancelled after this long.
  static const flowTimeout = Duration(seconds: 60);

  late final WallboxController _c = context.wallbox;
  late _Step _step;
  late ChargingStatus _lastStatus = _c.chargingStatus;
  StreamSubscription<RfidEvent>? _rfidSub;
  String? _user;
  String? _failure;
  final List<Timer> _timers = [];
  Timer? _flowTimer;

  /// Authorization this sheet starts with (issued by the wallbox at ACCESS_GRANTED).
  String? _authId;

  /// Wallbox boot this flow belongs to; a different boot ID = ESP32 rebooted.
  String? _bootId;

  /// The flow ended (timeout, disconnect, reboot, fault, cancel): nothing is
  /// sent to the wallbox any more, in particular never a START.
  bool _closed = false;
  bool _startSent = false;
  bool _cancelSent = false;

  @override
  void initState() {
    super.initState();
    _step = switch (_c.chargingStatus) {
      ChargingStatus.ready => _Step.safetyCheck,
      ChargingStatus.authenticationRequired => _Step.waitingCard,
      ChargingStatus.authenticating => _Step.verifying,
      _ => _Step.preparingReader,
    };
    _bootId = _c.status.bootId;
    if (_step == _Step.safetyCheck) _authId = _c.status.authId;
    _rfidSub = _c.rfidEvents.listen(_onRfid);
    _c.addListener(_onWallbox);
    if (_step == _Step.preparingReader) _requestAuth();
    _armTimeout();
    // START is never sent automatically: the user presses START CHARGING.
  }

  @override
  void dispose() {
    _rfidSub?.cancel();
    _c.removeListener(_onWallbox);
    _flowTimer?.cancel();
    for (final t in _timers) {
      t.cancel();
    }
    // Sheet closed (swipe, back, navigation) without starting: release the
    // wallbox authorization so a later card tap cannot complete this flow.
    if (!_startSent) _cancelOnWallbox();
    super.dispose();
  }

  void _after(Duration d, VoidCallback f) => _timers.add(Timer(d, () {
        if (mounted && !_closed) f();
      }));

  void _armTimeout() {
    _flowTimer?.cancel();
    _flowTimer = Timer(flowTimeout, () {
      if (!mounted || _startSent) return;
      _abort('No START within ${flowTimeout.inSeconds} s. The card authorization was cancelled.', cancelOnWallbox: true);
    });
  }

  void _go(_Step s) {
    if (!mounted || s == _step) return;
    setState(() => _step = s);
  }

  Future<void> _requestAuth() async {
    if (_closed) return;
    final r = await _c.requestAuthorization();
    if (!mounted || _closed) return;
    if (r.ok) {
      _go(_Step.waitingCard);
    } else {
      _abort(rejectionMessage(r.rejection!));
    }
  }

  /// Ends the flow for good (until TRY AGAIN starts a fresh one).
  void _abort(String message, {bool cancelOnWallbox = false}) {
    if (_closed) return;
    _closed = true;
    _flowTimer?.cancel();
    for (final t in _timers) {
      t.cancel();
    }
    if (cancelOnWallbox) _cancelOnWallbox();
    _failure = message;
    _go(_Step.failed);
  }

  void _cancelOnWallbox() {
    if (_cancelSent || _startSent) return;
    final s = _c.chargingStatus;
    if (s == ChargingStatus.authenticationRequired || s == ChargingStatus.authenticating || s == ChargingStatus.ready) {
      _cancelSent = true;
      unawaited(_c.cancelAuthorization());
    }
  }

  void _onWallbox() {
    if (_closed) return;
    final s = _c.chargingStatus;
    if (s == ChargingStatus.gridOff) return _abort('Grid power was lost. EV charging is unavailable until it returns.');
    if (s == ChargingStatus.fault) return _abort('The wallbox reported a fault. See the Charger tab.');
    if (!_c.isLive) return _abort('Connection to the wallbox was interrupted. The start was cancelled.');
    final boot = _c.status.bootId;
    if (_bootId == null) {
      _bootId = boot;
    } else if (boot != null && boot != _bootId) {
      return _abort('The wallbox restarted. The start was cancelled.');
    }
    // React to state *transitions* only. The controller also notifies for
    // unrelated reasons (e.g. an event frame arriving before the next
    // telemetry frame); re-reading an unchanged, older state must not undo
    // a newer RFID result.
    if (s == _lastStatus) return;
    _lastStatus = s;
    final rfid = _c.status.rfidState;
    switch (_step) {
      case _Step.waitingCard || _Step.denied when s == ChargingStatus.authenticating:
        _go(_Step.verifying);
      // Telemetry fallback: works even if the one-shot rfid frame is missed
      // (and with the HTTP-polling transport, which carries no rfid frames).
      case _Step.waitingCard || _Step.verifying when s == ChargingStatus.authenticationRequired && rfid == RfidState.denied:
        _go(_Step.denied);
      case _Step.waitingCard || _Step.verifying when s == ChargingStatus.ready:
        _accepted(null);
      case _Step.preparing when s == ChargingStatus.ready:
        _toSafetyCheck();
      case _Step.starting when s == ChargingStatus.charging:
        _started();
      case _Step.safetyCheck || _Step.waitingCard when s == ChargingStatus.idle:
        _abort('Authorization expired. Tap your card again to start.');
      default:
        break;
    }
  }

  void _onRfid(RfidEvent e) {
    if (_closed) return;
    switch (e.result) {
      case RfidResult.accepted:
        _accepted(e.userLabel);
      case RfidResult.denied:
        if (context.settings.haptics) HapticFeedback.vibrate();
        _go(_Step.denied);
      case RfidResult.readerError:
        _go(_Step.readerError);
    }
  }

  void _accepted(String? user) {
    if (_closed) return;
    // Either the rfid frame or the READY telemetry may arrive first.
    const after = {_Step.verified, _Step.preparing, _Step.safetyCheck, _Step.starting, _Step.started};
    if (after.contains(_step)) {
      _user ??= user;
      return;
    }
    if (context.settings.haptics) HapticFeedback.mediumImpact();
    _user = user;
    _go(_Step.verified);
    _after(const Duration(milliseconds: 1400), () {
      _go(_Step.preparing);
      _after(const Duration(milliseconds: 900), () {
        if (_c.chargingStatus == ChargingStatus.ready) _toSafetyCheck();
      });
    });
  }

  /// "Ready to charge": waits for the user's explicit START press.
  void _toSafetyCheck() {
    _authId ??= _c.status.authId;
    _go(_Step.safetyCheck);
  }

  Future<void> _start() async {
    if (_closed || _startSent) return;
    _startSent = true;
    _flowTimer?.cancel();
    _go(_Step.starting);
    final r = await _c.startCharging(authId: _authId ?? _c.status.authId);
    if (!mounted) return;
    if (!r.ok) {
      _startSent = false;
      return _abort(rejectionMessage(r.rejection!));
    }
    if (_c.chargingStatus == ChargingStatus.charging) _started();
  }

  void _started() {
    if (_step == _Step.started) return;
    if (context.settings.haptics) HapticFeedback.mediumImpact();
    _go(_Step.started);
    _timers.add(Timer(const Duration(milliseconds: 1300), () {
      if (mounted) Navigator.of(context).maybePop();
    }));
  }

  /// Fresh flow after a failure (new authorization, new timeout).
  void _retry() {
    _closed = false;
    _startSent = false;
    _cancelSent = false;
    _failure = null;
    _authId = null;
    _bootId = _c.status.bootId;
    _lastStatus = _c.chargingStatus;
    _go(_Step.preparingReader);
    _armTimeout();
    _requestAuth();
  }

  Future<void> _cancel() async {
    _cancelOnWallbox();
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.xl),
        child: AnimatedSize(
          duration: Motion.base,
          curve: Motion.standard,
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(
            duration: Motion.base,
            switchInCurve: Motion.standard,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(position: Tween(begin: const Offset(0, 0.03), end: Offset.zero).animate(a), child: child),
            ),
            child: KeyedSubtree(key: ValueKey(_step), child: _content(context)),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    switch (_step) {
      case _Step.preparingReader:
        return _RfidStage(mode: RfidVisualMode.verifying, title: context.trs('PREPARING READER'), body: 'Asking the wallbox to accept a card…');
      case _Step.waitingCard:
        return _RfidStage(
          mode: RfidVisualMode.waiting,
          title: context.trs('READY FOR AUTHENTICATION'),
          body: 'Tap your RFID card on the wallbox reader.',
          footer: _footer(simulate: true),
        );
      case _Step.verifying:
        return _RfidStage(mode: RfidVisualMode.verifying, title: context.trs('VERIFYING CARD'), body: 'Hold on — checking your card…');
      case _Step.verified:
        return _RfidStage(
          mode: RfidVisualMode.success,
          title: context.trs('CARD VERIFIED'),
          body: 'Welcome, ${_user ?? 'User'}',
          emphasizeBody: true,
        );
      case _Step.preparing:
        return _RfidStage(mode: RfidVisualMode.preparing, title: context.trs('PREPARING CHARGER'), body: 'Waiting for the wallbox to confirm authorization…');
      case _Step.safetyCheck:
        return _SafetyCheck(controller: _c, onStart: _start, onCancel: _cancel);
      case _Step.starting:
        return _RfidStage(
          mode: RfidVisualMode.preparing,
          title: context.trs('STARTING'),
          body: 'The wallbox is validating system state and closing the contactor…',
        );
      case _Step.started:
        return _RfidStage(mode: RfidVisualMode.success, title: context.trs('CHARGING STARTED'), body: 'Energy is flowing to your vehicle.');
      case _Step.denied:
        return _RfidStage(
          mode: RfidVisualMode.denied,
          title: context.trs('ACCESS DENIED'),
          body: 'This card isn’t authorized for this wallbox. Try another card or contact the wallbox owner.',
          footer: _footer(simulate: true, retry: false),
        );
      case _Step.readerError:
        return _RfidStage(
          mode: RfidVisualMode.denied,
          title: context.trs('CARD READER UNAVAILABLE'),
          body: 'The wallbox can’t read cards right now. Try again in a moment.',
          footer: _footer(retry: true),
        );
      case _Step.failed:
        return _RfidStage(
          mode: RfidVisualMode.denied,
          title: context.trs('CAN’T START CHARGING'),
          body: _failure ?? 'The wallbox declined the request.',
          footer: _footer(retry: true),
        );
    }
  }

  Widget _footer({bool simulate = false, bool retry = false}) {
    final p = context.palette;
    final sim = _c.simulator;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (simulate && sim != null) ...[
          const SizedBox(height: Space.lg),
          Container(
            padding: const EdgeInsets.all(Space.md),
            decoration: BoxDecoration(
              borderRadius: Radii.control,
              border: Border.all(color: p.border),
              color: p.surfaceSunken,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(context.trs('SIMULATOR · CARD AT READER'), style: AppType.overline(p), textAlign: TextAlign.center),
                const SizedBox(height: Space.sm),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: () => sim.presentCard(valid: true),
                        child: Text(context.trs('Valid card'), style: TextStyle(fontSize: 13)),
                      ),
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: () => sim.presentCard(valid: false),
                        child: Text(context.trs('Unknown card'), style: TextStyle(fontSize: 13)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: Space.lg),
        if (retry)
          FilledButton(
            onPressed: _retry,
            child: Text(context.trs('TRY AGAIN')),
          ),
        TextButton(
          onPressed: _cancel,
          style: TextButton.styleFrom(foregroundColor: p.textSecondary, minimumSize: const Size.fromHeight(48)),
          child: Text(context.trs('CANCEL')),
        ),
      ],
    );
  }
}

class _RfidStage extends StatelessWidget {
  const _RfidStage({required this.mode, required this.title, required this.body, this.footer, this.emphasizeBody = false});

  final RfidVisualMode mode;
  final String title;
  final String body;
  final Widget? footer;
  final bool emphasizeBody;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = switch (mode) {
      RfidVisualMode.success || RfidVisualMode.preparing => p.positive,
      RfidVisualMode.denied => p.critical,
      _ => p.accent,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.sm),
        Center(child: RfidVisual(mode: mode, size: 168)),
        const SizedBox(height: Space.xl),
        Semantics(
          liveRegion: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 2, color: color),
          ),
        ),
        const SizedBox(height: Space.sm),
        Text(
          body,
          textAlign: TextAlign.center,
          style: emphasizeBody ? Theme.of(context).textTheme.headlineSmall : Theme.of(context).textTheme.bodyMedium,
        ),
        ?footer,
        if (footer == null) const SizedBox(height: Space.xxl),
      ],
    );
  }
}

class _SafetyCheck extends StatelessWidget {
  const _SafetyCheck({required this.controller, required this.onStart, required this.onCancel});

  final WallboxController controller;
  final VoidCallback onStart;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.status;
        final checks = [
          // Without a voltage sensor these cannot be measured; the wallbox decides.
          (s.gridMeasured ? 'Grid power present' : 'Grid power: not measured (no voltage sensor)', s.gridAvailable),
          (s.voltageSensorStatus == SensorStatus.notInstalled ? 'Voltage sensor: not installed' : 'Voltage sensing OK',
              s.voltageSensorStatus == SensorStatus.ok || s.voltageSensorStatus == SensorStatus.notInstalled),
          ('Current sensing OK', s.currentSensorStatus == SensorStatus.ok),
          ('Contactor open, ready to switch', s.contactorState == ContactorState.open),
          ('No active faults', controller.faults.where((f) => f != FaultCode.rfidReader).isEmpty),
          ('Card verified', controller.chargingStatus == ChargingStatus.ready),
        ];
        final ok = checks.every((c) => c.$2);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.verified_rounded, color: p.positive),
                const SizedBox(width: Space.sm),
                Text(context.trs('READY TO CHARGE'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 2, color: p.positive)),
              ],
            ),
            const SizedBox(height: Space.sm),
            Text(context.trs('System check reported by the wallbox'), style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: Space.lg),
            Container(
              decoration: BoxDecoration(color: p.surfaceSunken, borderRadius: Radii.control, border: Border.all(color: p.border)),
              padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
              child: Column(
                children: [
                  for (final (label, pass) in checks)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Row(
                        children: [
                          Icon(pass ? Icons.check_circle_rounded : Icons.cancel_rounded, size: 18, color: pass ? p.positive : p.critical),
                          const SizedBox(width: Space.md),
                          Expanded(child: Text(label, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.textPrimary))),
                          Text(pass ? 'PASS' : 'FAIL', style: AppType.overline(p).copyWith(color: pass ? p.positive : p.critical)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: Space.md),
            Text(
              'The wallbox makes the final decision and switches the contactor. The app only sends the request.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: Space.xl),
            FilledButton.icon(
              onPressed: ok ? onStart : null,
              icon: const Icon(Icons.bolt_rounded),
              label: Text(context.trs('START CHARGING')),
            ),
            TextButton(
              onPressed: onCancel,
              style: TextButton.styleFrom(foregroundColor: p.textSecondary, minimumSize: const Size.fromHeight(48)),
              child: Text(context.trs('CANCEL')),
            ),
          ],
        );
      },
    );
  }
}
