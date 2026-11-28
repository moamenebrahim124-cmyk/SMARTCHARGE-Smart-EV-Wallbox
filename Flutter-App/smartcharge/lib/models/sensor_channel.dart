// Per-sensor validity (2026-11-17, findings F1/F2).
//
// The firmware reports each measurement channel on its own
// (`sensors.detail.voltage` / `sensors.detail.current`): a fault in one sensor
// no longer hides the other. This file is the app side of that contract —
// see docs/ESP32_PROTOCOL.md §sensors and
// firmware/smartcharge_wallbox/src/metering/ChannelValidity.h.
//
// No widgets; only package:flutter/foundation for @immutable (like the other models).

import 'package:flutter/foundation.dart';

/// State of ONE measurement channel, as decided by the firmware.
enum ChannelState {
  /// Valid reading.
  ok('OK', true, 'OK', 'سليم'),

  /// Voltage below the no-AC threshold: no supply at the sensor (valid "0 V").
  noAc('NO_AC', true, 'No AC', 'لا يوجد جهد متردد'),

  /// Current below the noise cut-off: no load (valid "0 A").
  noLoad('NO_LOAD', true, 'No load (0 A)', 'لا يوجد حمل (0 أمبير)'),
  starting('STARTING', false, 'Starting', 'جاري البدء'),
  notCalibrated('NOT_CALIBRATED', false, 'Not calibrated', 'غير معاير'),
  flatSignal('FLAT_SIGNAL', false, 'Flat signal', 'إشارة ثابتة'),

  /// Flat at an ADC rail: sensor most likely disconnected / shorted / unpowered.
  flatAtRail('FLAT_AT_RAIL', false, 'Sensor disconnected?', 'الحساس غالبًا مفصول'),
  midpointOut('MIDPOINT_OUT_OF_RANGE', false, 'Bias out of range', 'نقطة المنتصف خارج النطاق'),
  clipping('CLIPPING', false, 'Clipping', 'تشبع الإشارة'),
  freqOut('FREQ_OUT_OF_RANGE', false, 'Frequency out of range', 'التردد خارج النطاق'),
  sensorError('SENSOR_ERROR', false, 'Sensor error', 'خطأ في الحساس'),

  /// No sensor fitted on this channel (fw 1.7.0 build config): no value, not a fault.
  notInstalled('NOT_INSTALLED', false, 'Not installed', 'غير مركّب'),

  /// CT_NOISE_FILTER: current below the CT noise gate — treated as no load. fw 1.8.0 sends
  /// currentA = 0.0 (shown as 0.0 A); this state is shown only on the engineering screen.
  belowNoiseFloor('BELOW_NOISE_FLOOR', true, 'Below noise floor', 'أقل من مستوى الضوضاء'),
  unknown('UNKNOWN', false, 'Unknown', 'غير معروف');

  const ChannelState(this.wire, this.valid, this.labelEn, this.labelAr);
  final String wire;

  /// The channel's value may be used (OK, NO_AC, NO_LOAD).
  final bool valid;
  final String labelEn;
  final String labelAr;

  String label(String lang) => lang == 'ar' ? labelAr : labelEn;

  /// The sensor is likely not connected (FLAT_AT_RAIL).
  bool get disconnected => this == flatAtRail;

  static ChannelState fromWire(Object? s) {
    for (final c in values) {
      if (c.wire == s) return c;
    }
    return unknown;
  }
}

/// Calibration provenance of a channel factor (`cal` in the telemetry).
enum CalProvenance {
  /// Set with the guarded `cal` command against a reference meter.
  reference('REFERENCE'),

  /// A reference factor stored by older firmware without the guards — may be
  /// stale (e.g. ZMPT trimpot changed later). Needs physical verification.
  referenceUnverified('REFERENCE_UNVERIFIED'),

  /// Nominal sensor rating (uncalibrated).
  nominal('NOMINAL'),
  none('NONE'),
  simulated('SIMULATED'),
  unknown('UNKNOWN');

  const CalProvenance(this.wire);
  final String wire;

  bool get verified => this == reference;

  static CalProvenance fromWire(Object? s) {
    for (final c in values) {
      if (c.wire == s) return c;
    }
    return unknown;
  }
}

/// What the user should read a value as. Keeps "device offline", "invalid",
/// "disconnected", "no AC" and "no load (0 A)" apart — never one zero.
enum ReadingKind { valid, noAc, noLoad, invalid, disconnected, offline }

@immutable
class SensorChannelInfo {
  const SensorChannelInfo({
    required this.state,
    this.fault = false,
    this.minMv,
    this.maxMv,
    this.meanMv,
    this.acRmsMv,
    this.factor,
    this.calibration = CalProvenance.unknown,
    this.sensor,
    this.pin,
    this.model,
    this.nominalAPerV,
    this.noiseCutoffA,
    this.noAcBelowV,
    this.calibrationRequired = false,
  });

  final ChannelState state;

  /// Sustained invalid data: the firmware raised VOLTAGE_SENSOR / CURRENT_SENSOR.
  final bool fault;
  final double? minMv, maxMv, meanMv, acRmsMv;

  /// V or A per 1 V RMS at the pin.
  final double? factor;
  final CalProvenance calibration;
  final String? sensor;
  final int? pin;

  /// Current channel only: active CT model and its nominal scale.
  final String? model;
  final double? nominalAPerV;
  final double? noiseCutoffA;

  /// Voltage channel only.
  final double? noAcBelowV;

  /// Current channel only (fw 1.8.0): the measured idle floor is above 1.0 A, so the
  /// firmware cannot hide noise any more — the app shows "Calibration required".
  final bool calibrationRequired;

  bool get valid => state.valid;

  ReadingKind get kind => switch (state) {
        ChannelState.ok => ReadingKind.valid,
        ChannelState.noAc => ReadingKind.noAc,
        ChannelState.noLoad => ReadingKind.noLoad,
        ChannelState.flatAtRail => ReadingKind.disconnected,
        _ => ReadingKind.invalid,
      };

  /// Engineering value of the pin AC RMS (e.g. the ghost volts of pin noise).
  double? get acValue => acRmsMv == null || factor == null ? null : acRmsMv! / 1000 * factor!;

  static double? _d(Object? v) => v is num ? v.toDouble() : null;

  factory SensorChannelInfo.fromJson(Map<String, dynamic> j) => SensorChannelInfo(
        state: ChannelState.fromWire(j['state']),
        fault: j['fault'] == true,
        minMv: _d(j['minMv']),
        maxMv: _d(j['maxMv']),
        meanMv: _d(j['meanMv']),
        acRmsMv: _d(j['acRmsMv']),
        factor: _d(j['factor']),
        calibration: CalProvenance.fromWire(j['cal']),
        sensor: j['sensor'] as String?,
        pin: (j['pin'] as num?)?.toInt(),
        model: j['model'] as String?,
        nominalAPerV: _d(j['nominalAPerV']),
        noiseCutoffA: _d(j['noiseCutoffA']),
        noAcBelowV: _d(j['noAcBelowV']),
        calibrationRequired: j['calibrationRequired'] == true,
      );

  Map<String, dynamic> toJson() => {
        'state': state.wire,
        'valid': valid,
        'fault': fault,
        'minMv': ?minMv,
        'maxMv': ?maxMv,
        'meanMv': ?meanMv,
        'acRmsMv': ?acRmsMv,
        'factor': ?factor,
        'cal': calibration.wire,
        'sensor': ?sensor,
        'pin': ?pin,
        'model': ?model,
        'nominalAPerV': ?nominalAPerV,
        'noiseCutoffA': ?noiseCutoffA,
        'noAcBelowV': ?noAcBelowV,
      };
}

/// The `sensors` block of a telemetry frame.
@immutable
class SensorReport {
  const SensorReport({this.voltage, this.current, this.invalidReason, this.powerValid});

  /// Null for firmware older than 1.6.0 (no per-channel detail).
  final SensorChannelInfo? voltage;
  final SensorChannelInfo? current;

  /// e.g. "V FLAT_AT_RAIL; I_car CLIPPING".
  final String? invalidReason;

  /// Power / PF / energy computed (both channels valid). Null = not reported.
  final bool? powerValid;

  bool get hasDetail => voltage != null || current != null;

  /// Voltage calibration still needs a physical check against a True-RMS meter.
  bool get voltageCalibrationPending => voltage != null && !voltage!.calibration.verified && voltage!.calibration != CalProvenance.simulated;

  static SensorReport? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = Map<String, dynamic>.from(raw);
    final det = j['detail'] is Map ? Map<String, dynamic>.from(j['detail'] as Map) : const <String, dynamic>{};
    SensorChannelInfo? ch(Object? o) => o is Map ? SensorChannelInfo.fromJson(Map<String, dynamic>.from(o)) : null;
    return SensorReport(
      voltage: ch(det['voltage']),
      current: ch(det['current']),
      invalidReason: j['invalidReason'] as String?,
      powerValid: j['powerValid'] as bool?,
    );
  }
}

/// How to show one value: the kind decides the text, the number is only used
/// for [ReadingKind.valid] (and is 0 for noAc / noLoad).
ReadingKind readingKindFor({required bool online, SensorChannelInfo? channel, double? value}) {
  if (!online) return ReadingKind.offline;
  if (channel != null) return channel.kind;
  return value == null ? ReadingKind.invalid : ReadingKind.valid;
}
