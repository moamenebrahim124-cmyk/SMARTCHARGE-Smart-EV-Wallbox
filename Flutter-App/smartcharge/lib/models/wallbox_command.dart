import 'package:flutter/foundation.dart';

import '../domain/data_source.dart';

/// Commands the app may send. The ESP32 validates every command against its
/// own state and remains the final authority over the relay/contactor.
enum WallboxCommand {
  requestAuthorization('REQUEST_AUTHORIZATION'),
  cancelAuthorization('CANCEL_AUTHORIZATION'),
  startCharging('START_CHARGING'),
  stopCharging('STOP_CHARGING'),
  pauseCharging('PAUSE_CHARGING'),
  resumeCharging('RESUME_CHARGING'),
  getStatus('GET_STATUS'),
  getMeasurements('GET_MEASUREMENTS'),
  getSession('GET_SESSION'),
  getSessions('GET_SESSIONS'),
  getEvents('GET_EVENTS'),
  setConfig('SET_CONFIG'),
  clearFaults('CLEAR_FAULTS');

  const WallboxCommand(this.wire);
  final String wire;
}

/// Why the wallbox refused a command.
enum CommandRejection {
  notAuthorized('NOT_AUTHORIZED'),
  gridUnavailable('GRID_UNAVAILABLE'),
  sensorFault('SENSOR_FAULT'),
  activeFault('ACTIVE_FAULT'),
  invalidState('INVALID_STATE'),
  busy('BUSY'),
  unsupported('UNSUPPORTED'),
  staleAuthorization('STALE_AUTHORIZATION'),
  duplicate('DUPLICATE'),
  houseLoadHigh('HOUSE_LOAD_HIGH'),
  houseCtUnavailable('HOUSE_CT_UNAVAILABLE'),

  /// Supply below the undervoltage stop threshold (Run 6: 195 V for 10 s; resume at >= 200 V for 30 s).
  undervoltage('UNDERVOLTAGE'),

  /// Remote command refused: the wallbox link is OFFLINE / RECONNECTED (Run 6 comm-loss policy).
  offline('OFFLINE'),

  /// Contactor anti-chatter (fw 1.7.0): no coil ON within the minimum OFF time
  /// (30 s) after the last OFF or a reboot. Try again shortly.
  minSwitchInterval('MIN_SWITCH_INTERVAL'),

  /// The physical command path refused a command whose origin is SIM.
  simOriginRejected('SIM_ORIGIN_REJECTED'),
  timeout('TIMEOUT'),
  notConnected('NOT_CONNECTED'),
  unknown('UNKNOWN');

  const CommandRejection(this.wire);
  final String wire;
  static CommandRejection fromWire(String? s) =>
      values.firstWhere((e) => e.wire == s, orElse: () => CommandRejection.unknown);
}

@immutable
class CommandResult {
  const CommandResult.ok() : ok = true, rejection = null;
  const CommandResult.rejected(CommandRejection this.rejection) : ok = false;

  final bool ok;
  final CommandRejection? rejection;
}

/// Wallbox configuration that the app can change (via SET_CONFIG).
@immutable
class WallboxConfig {
  const WallboxConfig({
    this.currentLimitA,
    this.autoStopEnergyWh,
    this.ctModelWire,
    this.name,
    this.undervoltageStopV,
    this.undervoltageStopS,
    this.undervoltageResumeV,
    this.undervoltageResumeS,
  });

  /// Software cutoff: the ESP32 opens the contactor if Irms exceeds this.
  /// (Without a control pilot the EV's draw cannot be throttled.)
  final double? currentLimitA;

  /// Stop the session once this much energy has been delivered. 0 = off.
  final double? autoStopEnergyWh;
  final String? ctModelWire;
  final String? name;

  /// Undervoltage policy (Run 6). The wallbox rejects a stop threshold <= 190 V
  /// (VA-Protector trip) and a resume threshold not above the stop threshold.
  final double? undervoltageStopV;
  final int? undervoltageStopS;
  final double? undervoltageResumeV;
  final int? undervoltageResumeS;
}

/// A command stamped with its origin. The physical command path
/// (ESP32 / cloud relay) rejects every request whose [origin] is SIM.
@immutable
class CommandRequest {
  const CommandRequest(this.command, {required this.origin, this.authId, this.config});

  final WallboxCommand command;
  final DataSource origin;

  /// START only: the authorization issued at ACCESS_GRANTED.
  final String? authId;

  /// SET_CONFIG only.
  final WallboxConfig? config;

  @override
  String toString() => '${command.wire}(origin=${origin.wire})';
}
