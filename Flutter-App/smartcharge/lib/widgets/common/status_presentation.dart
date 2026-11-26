import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../models/models.dart';
import '../../state/wallbox_controller.dart';

/// What the hero / headline should communicate. Combines link health with
/// the ESP32-reported charging state (link problems take precedence: stale
/// data must never be presented as live).
enum DisplayState {
  connecting,
  offline,
  commTimeout,
  available,
  rfidRequired,
  authenticating,
  readyToCharge,
  charging,
  paused,
  gridOff,
  fault,
  completed,
}

enum Tone { accent, positive, warning, critical, neutral }

extension ToneColor on Tone {
  Color color(AppPalette p) => switch (this) {
        Tone.accent => p.accent,
        Tone.positive => p.positive,
        Tone.warning => p.warning,
        Tone.critical => p.critical,
        Tone.neutral => p.neutral,
      };
}

@immutable
class StateVisual {
  const StateVisual(this.label, this.caption, this.tone, this.icon);
  final String label;
  final String caption;
  final Tone tone;
  final IconData icon;
}

DisplayState displayStateOf(WallboxController c) {
  switch (c.link.phase) {
    case LinkPhase.connecting:
      return DisplayState.connecting;
    case LinkPhase.disconnected || LinkPhase.unreachable:
      return DisplayState.offline;
    case LinkPhase.stale:
      return DisplayState.commTimeout;
    case LinkPhase.connected:
      if (!c.hasTelemetry) return DisplayState.connecting;
  }
  return switch (c.chargingStatus) {
    ChargingStatus.idle => DisplayState.available,
    ChargingStatus.authenticationRequired => DisplayState.rfidRequired,
    ChargingStatus.authenticating => DisplayState.authenticating,
    ChargingStatus.ready => DisplayState.readyToCharge,
    ChargingStatus.charging => DisplayState.charging,
    ChargingStatus.paused => DisplayState.paused,
    ChargingStatus.gridOff => DisplayState.gridOff,
    ChargingStatus.fault => DisplayState.fault,
    ChargingStatus.completed => DisplayState.completed,
  };
}

StateVisual visualOf(DisplayState s) => switch (s) {
      DisplayState.connecting => const StateVisual('CONNECTING', 'Reaching your wallbox…', Tone.accent, Icons.wifi_find_rounded),
      DisplayState.offline => const StateVisual('WALLBOX OFFLINE', 'The app can’t reach the wallbox', Tone.neutral, Icons.wifi_off_rounded),
      DisplayState.commTimeout => const StateVisual('NO DATA', 'Connection interrupted — values paused', Tone.warning, Icons.sync_problem_rounded),
      DisplayState.available => const StateVisual('READY', 'Tap your RFID card to begin', Tone.accent, Icons.ev_station_rounded),
      DisplayState.rfidRequired => const StateVisual('RFID REQUIRED', 'Tap your card on the wallbox', Tone.accent, Icons.contactless_rounded),
      DisplayState.authenticating => const StateVisual('AUTHENTICATING', 'Verifying card…', Tone.accent, Icons.contactless_rounded),
      DisplayState.readyToCharge => const StateVisual('READY TO CHARGE', 'Card verified · contactor open', Tone.positive, Icons.verified_rounded),
      DisplayState.charging => const StateVisual('CHARGING', 'Energy flowing to vehicle', Tone.positive, Icons.bolt_rounded),
      DisplayState.paused => const StateVisual('PAUSED', 'Session open · contactor open', Tone.neutral, Icons.pause_rounded),
      DisplayState.gridOff => const StateVisual('GRID OFF', 'EV charging unavailable', Tone.warning, Icons.power_off_rounded),
      DisplayState.fault => const StateVisual('FAULT', 'Charging blocked', Tone.critical, Icons.error_outline_rounded),
      DisplayState.completed => const StateVisual('COMPLETED', 'Session finished', Tone.positive, Icons.check_circle_outline_rounded),
    };

@immutable
class UserMessage {
  const UserMessage(this.title, this.body);
  final String title;
  final String body;
}

UserMessage faultMessage(FaultCode f) => switch (f) {
      FaultCode.voltageSensor => const UserMessage('Voltage sensing unavailable',
          'The wallbox can’t read the grid voltage, so it won’t start charging. Check the voltage sensor wiring.'),
      FaultCode.currentSensor => const UserMessage('Current sensing unavailable',
          'The wallbox can’t measure charging current, so it won’t start charging. Check the current transformer clamp.'),
      FaultCode.invalidMeasurement => const UserMessage('Measurements look wrong',
          'Readings are outside plausible limits. Charging is blocked until they return to normal.'),
      FaultCode.contactor => const UserMessage('Contactor not responding',
          'The switching unit didn’t behave as commanded. Charging is blocked. Have the installation inspected.'),
      FaultCode.overcurrent => const UserMessage('Current limit exceeded',
          'The vehicle drew more than the configured limit, so the wallbox stopped charging.'),
      FaultCode.voltageOutOfRange => const UserMessage('Grid voltage out of range',
          'Supply voltage is outside the normal operating window. Charging paused until it recovers.'),
      FaultCode.frequencyOutOfRange => const UserMessage('Grid frequency out of range',
          'Mains frequency is unusual. Charging paused until it recovers.'),
      FaultCode.contactorWelded => const UserMessage('Possible welded contactor',
          'Current is flowing although the contactor is open. Switch off the RCCB, remove the plug and have the contactor inspected.'),
      FaultCode.rfidReader => const UserMessage('Card reader unavailable',
          'New sessions can’t be authorized right now. A session already in progress is not affected.'),
    };

String rejectionMessage(CommandRejection r) => switch (r) {
      CommandRejection.notAuthorized => 'Tap your RFID card on the wallbox first.',
      CommandRejection.gridUnavailable => 'Grid power is unavailable. EV charging can’t start.',
      CommandRejection.sensorFault => 'A measurement sensor needs attention. Charging can’t start.',
      CommandRejection.activeFault => 'The wallbox reports a fault. Check the Charger tab.',
      CommandRejection.invalidState => 'That action isn’t available right now.',
      CommandRejection.busy => 'The wallbox is busy. Try again in a moment.',
      CommandRejection.unsupported => 'This wallbox firmware doesn’t support that yet.',
      CommandRejection.staleAuthorization => 'The card authorization has expired. Tap your card again.',
      CommandRejection.duplicate => 'That request was already sent.',
      CommandRejection.houseLoadHigh => 'House load is too high. Charging waits for headroom.',
      CommandRejection.houseCtUnavailable => 'House current reading unavailable. Charging can’t start.',
      CommandRejection.undervoltage =>
        'Supply voltage is too low (below 195 V). Charging waits until it is back at 200 V or more for 30 s.',
      CommandRejection.offline =>
        'The wallbox is OFFLINE or still syncing after reconnecting. Only STOP is accepted remotely — START and settings wait until it is back online.',
      CommandRejection.minSwitchInterval =>
        'The contactor was switched off less than 30 s ago. To protect it, charging can start again in a few seconds.',
      CommandRejection.simOriginRejected => 'Blocked: a simulator command can never reach the real wallbox.',
      CommandRejection.timeout => 'The wallbox didn’t respond. Check the Wi-Fi connection.',
      CommandRejection.notConnected => 'Not connected to the wallbox.',
      CommandRejection.unknown => 'The wallbox declined the request.',
    };

String sessionStatusLabel(SessionFinalStatus s) => switch (s) {
      SessionFinalStatus.active => 'In progress',
      SessionFinalStatus.completed => 'Completed',
      SessionFinalStatus.stoppedByUser => 'Stopped by user',
      SessionFinalStatus.autoStopped => 'Energy target reached',
      SessionFinalStatus.gridLoss => 'Grid power lost',
      SessionFinalStatus.fault => 'Stopped by fault',
      SessionFinalStatus.communicationLoss => 'Connection lost',
    };

Tone sessionStatusTone(SessionFinalStatus s) => switch (s) {
      SessionFinalStatus.active => Tone.positive,
      SessionFinalStatus.completed || SessionFinalStatus.autoStopped => Tone.positive,
      SessionFinalStatus.stoppedByUser => Tone.neutral,
      SessionFinalStatus.gridLoss || SessionFinalStatus.communicationLoss => Tone.warning,
      SessionFinalStatus.fault => Tone.critical,
    };

String authMethodLabel(AuthenticationMethod m) => switch (m) {
      AuthenticationMethod.rfid => 'RFID card',
      AuthenticationMethod.app => 'App',
      AuthenticationMethod.none => 'Not required',
    };
