import 'package:flutter/foundation.dart';

import 'sensor_channel.dart';

enum ContactorState {
  open('OPEN'),
  closed('CLOSED'),

  /// Commanded state and feedback disagree (e.g. welded / not pulling in).
  fault('FAULT');

  const ContactorState(this.wire);
  final String wire;
  static ContactorState fromWire(String? s) =>
      values.firstWhere((e) => e.wire == s, orElse: () => ContactorState.open);
}

enum RfidState {
  ready('READY'),
  authenticated('AUTHENTICATED'),
  denied('DENIED'),
  error('ERROR');

  const RfidState(this.wire);
  final String wire;
  static RfidState fromWire(String? s) => values.firstWhere((e) => e.wire == s, orElse: () => RfidState.error);
}

/// Legacy per-channel summary (`sensors.voltage` / `sensors.current`).
/// INVALID = this channel's latest window was rejected (F2, 2026-11-17: the app
/// used to map INVALID to UNKNOWN). Details: [SensorReport].
enum SensorStatus {
  ok('OK'),
  invalid('INVALID'),
  error('ERROR'),

  /// No sensor fitted on this channel (firmware build config): values are
  /// unavailable, which is not a fault.
  notInstalled('NOT_INSTALLED'),
  unknown('UNKNOWN');

  const SensorStatus(this.wire);
  final String wire;
  static SensorStatus fromWire(String? s) =>
      values.firstWhere((e) => e.wire == s, orElse: () => SensorStatus.unknown);
}

/// Voltage-output SCT-013 variants (INTERNAL burden, 1 V RMS at rated current).
/// The fitted sensor is the SCT-013-100 "100A/1V" (user-confirmed, EV line,
/// GPIO34): nominal 100 A per V RMS before calibration, no external burden.
/// The current-output SCT-013-000 (50 mA, needs an external burden resistor) is
/// not supported (Run 5) — the firmware rejects it.
enum CtModel {
  sct013_015('SCT-013-015', 15, '15A/1V — voltage output, internal burden'),
  sct013_020('SCT-013-020', 20, '20A/1V — voltage output, internal burden'),
  sct013_030('SCT-013-030', 30, '30A/1V — voltage output, internal burden'),
  sct013_050('SCT-013-050', 50, '50A/1V — voltage output, internal burden'),
  sct013_100('SCT-013-100', 100, '100A/1V — voltage output, internal burden (fitted)');

  const CtModel(this.wire, this.ratedA, this.description);
  final String wire;
  final int ratedA;
  final String description;

  /// Nominal scale before calibration [A per V RMS at the ADC pin].
  double get ampsPerVolt => ratedA.toDouble();

  static const fitted = CtModel.sct013_100;
  static CtModel fromWire(String? s) => values.firstWhere((e) => e.wire == s, orElse: () => fitted);
}

/// Undervoltage policy as reported by the wallbox (Run 6; `device.config.undervoltage`
/// + `power.undervoltage`). Defaults = the user-confirmed policy.
@immutable
class UndervoltageInfo {
  const UndervoltageInfo({
    this.stopBelowV = 195,
    this.stopAfterS = 10,
    this.resumeAtV = 200,
    this.resumeAfterS = 30,
    this.phase = 'OK',
    this.pausedByUndervoltage = false,
  });

  final double stopBelowV;
  final int stopAfterS;
  final double resumeAtV;
  final int resumeAfterS;

  /// OK | LOW_PENDING | UNDERVOLTAGE | RECOVERING.
  final String phase;
  final bool pausedByUndervoltage;

  bool get active => phase == 'UNDERVOLTAGE' || phase == 'RECOVERING';
  String get summary => 'Pause below ${stopBelowV.toStringAsFixed(0)} V for $stopAfterS s · '
      'resume at ≥ ${resumeAtV.toStringAsFixed(0)} V for $resumeAfterS s';
}

/// Health and configuration of the physical wallbox.
@immutable
class WallboxStatus {
  const WallboxStatus({
    required this.deviceId,
    required this.name,
    required this.online,
    required this.gridAvailable,
    required this.charging,
    required this.contactorState,
    required this.rfidState,
    required this.backupActive,
    required this.voltageSensorStatus,
    required this.currentSensorStatus,
    required this.firmwareVersion,
    this.wifiRssi,
    this.uptime,
    this.currentLimitA,
    this.ctModel,
    this.authId,
    this.bootId,
    this.currentCalibrated,
    this.demoMode = false,
    this.loadManagementNote,
    this.measurementSource,
    this.autoStopWh,
    this.undervoltage,
    this.deviceLink,
    this.offlineBufferSamples,
    this.sensors,
    this.relayMode,
    this.relayOutputOn,
    this.relayBlock,
    this.gridMeasured = true,
  });

  final String deviceId;
  final String name;

  /// ESP32 reachable and sending fresh telemetry.
  final bool online;

  /// Household AC present (derived by the ESP32 from the ZMPT101B waveform).
  final bool gridAvailable;
  final bool charging;
  final ContactorState contactorState;
  final RfidState rfidState;

  /// Low-voltage electronics are running from the backup battery.
  /// This battery NEVER supplies the EV outlet.
  final bool backupActive;
  final SensorStatus voltageSensorStatus;
  final SensorStatus currentSensorStatus;
  final String firmwareVersion;
  final int? wifiRssi;
  final Duration? uptime;
  final double? currentLimitA;
  final CtModel? ctModel;

  /// Authorization ID issued by the wallbox at ACCESS_GRANTED; START must carry
  /// it (single use, 60 s). Null when no START may be sent.
  final String? authId;

  /// Random per wallbox boot; a change means the ESP32 rebooted.
  final String? bootId;

  /// Car/box CT factor verified against a reference (hw.currentCal). Null when
  /// the firmware does not report it (simulated measurement builds).
  final bool? currentCalibrated;

  /// Firmware built with DEMO_MODE=1 (no load connected, 60 s auto-stop).
  final bool demoMode;

  /// Load management state + reason, e.g. "DISABLED — House CT not installed - load management DISABLED (no house sensor)"
  /// (Run 4: the box has no house CT; firmware HOUSE_CT_INSTALLED=0).
  final String? loadManagementNote;

  /// Where the electrical values come from, as reported by the firmware
  /// (`device.hw.measurement` / `device.source`): 'REAL' or 'SIMULATED'.
  /// Null when the firmware does not say (older builds).
  final String? measurementSource;

  /// Session energy target enforced by the ESP32 (`config.autoStopWh`); null or 0 = off.
  final double? autoStopWh;

  /// Undervoltage policy + live phase (Run 6). Null for older firmware.
  final UndervoltageInfo? undervoltage;

  /// The wallbox's own view of its control link (Run 6 comm-loss policy):
  /// ONLINE | OFFLINE | RECONNECTED. Null for older firmware.
  final String? deviceLink;

  /// Telemetry samples the wallbox buffered during an outage (not yet synced).
  final int? offlineBufferSamples;

  /// Per-channel sensor detail (state, reason, pin stats, calibration, CT
  /// model). Null for firmware older than 1.6.0 and for simulated sources
  /// that do not provide it.
  final SensorReport? sensors;

  /// Contactor-coil relay driver as built (`device.hw.relay`): DISABLED (GPIO12
  /// held LOW, coil never energized) | GPIO12_DEMO | GPIO12. Null for old firmware.
  final String? relayMode;

  /// Actual coil-driver pin level reported by firmware >= 1.7.0 (software-
  /// reported; there is no auxiliary contact to confirm the contactor itself).
  final bool? relayOutputOn;

  /// Why the coil output is OFF (`device.hw.relayBlock`), e.g. HW_DISABLED,
  /// LOGIC_OFF, FAULT, HEARTBEAT_LOST, MEASUREMENT_STALE; NONE while ON.
  final String? relayBlock;

  /// False when the wallbox has no voltage sensor (`power.gridMeasured`): grid
  /// presence is then NOT measured and must be shown as "not measured".
  /// [gridAvailable] is true in that case only in the sense "no loss detected".
  final bool gridMeasured;

  /// Grid text for the UI that never claims an unmeasured grid.
  String get gridLabel => !gridMeasured ? 'Not measured (no voltage sensor)' : (gridAvailable ? 'Available' : 'No AC');

  bool get sensorsHealthy => voltageSensorStatus == SensorStatus.ok && currentSensorStatus == SensorStatus.ok;

  static const unknown = WallboxStatus(
    deviceId: '—',
    name: 'Wallbox',
    online: false,
    gridAvailable: false,
    charging: false,
    contactorState: ContactorState.open,
    rfidState: RfidState.ready,
    backupActive: false,
    voltageSensorStatus: SensorStatus.unknown,
    currentSensorStatus: SensorStatus.unknown,
    firmwareVersion: '—',
  );

  WallboxStatus copyWith({
    String? deviceId,
    String? name,
    bool? online,
    bool? gridAvailable,
    bool? charging,
    ContactorState? contactorState,
    RfidState? rfidState,
    bool? backupActive,
    SensorStatus? voltageSensorStatus,
    SensorStatus? currentSensorStatus,
    String? firmwareVersion,
    int? wifiRssi,
    Duration? uptime,
    double? currentLimitA,
    CtModel? ctModel,
    String? authId,
    String? bootId,
    bool? currentCalibrated,
    bool? demoMode,
    String? loadManagementNote,
    String? measurementSource,
    double? autoStopWh,
    UndervoltageInfo? undervoltage,
    String? deviceLink,
    int? offlineBufferSamples,
    SensorReport? sensors,
    String? relayMode,
    bool? relayOutputOn,
    String? relayBlock,
    bool? gridMeasured,
  }) {
    return WallboxStatus(
      deviceId: deviceId ?? this.deviceId,
      name: name ?? this.name,
      online: online ?? this.online,
      gridAvailable: gridAvailable ?? this.gridAvailable,
      charging: charging ?? this.charging,
      contactorState: contactorState ?? this.contactorState,
      rfidState: rfidState ?? this.rfidState,
      backupActive: backupActive ?? this.backupActive,
      voltageSensorStatus: voltageSensorStatus ?? this.voltageSensorStatus,
      currentSensorStatus: currentSensorStatus ?? this.currentSensorStatus,
      firmwareVersion: firmwareVersion ?? this.firmwareVersion,
      wifiRssi: wifiRssi ?? this.wifiRssi,
      uptime: uptime ?? this.uptime,
      currentLimitA: currentLimitA ?? this.currentLimitA,
      ctModel: ctModel ?? this.ctModel,
      authId: authId ?? this.authId,
      bootId: bootId ?? this.bootId,
      currentCalibrated: currentCalibrated ?? this.currentCalibrated,
      demoMode: demoMode ?? this.demoMode,
      loadManagementNote: loadManagementNote ?? this.loadManagementNote,
      measurementSource: measurementSource ?? this.measurementSource,
      autoStopWh: autoStopWh ?? this.autoStopWh,
      undervoltage: undervoltage ?? this.undervoltage,
      deviceLink: deviceLink ?? this.deviceLink,
      offlineBufferSamples: offlineBufferSamples ?? this.offlineBufferSamples,
      sensors: sensors ?? this.sensors,
      relayMode: relayMode ?? this.relayMode,
      relayOutputOn: relayOutputOn ?? this.relayOutputOn,
      relayBlock: relayBlock ?? this.relayBlock,
      gridMeasured: gridMeasured ?? this.gridMeasured,
    );
  }
}

/// Human-readable contactor-coil relay build mode (`device.hw.relay`).
String relayModeLabel(String? mode) => switch (mode) {
      null => 'Not reported',
      'DISABLED' => 'Disabled — GPIO12 held LOW, coil never energized',
      'GPIO12_DEMO' => 'Enabled (demo build, 60 s limit)',
      'GPIO12' => 'Enabled (commissioned build)',
      _ => mode,
    };
