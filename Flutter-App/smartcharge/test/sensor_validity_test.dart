// Per-channel sensor validity (2026-11-17): findings F1 / F2 on the app side.
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/esp32/esp32_codec.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/virtual_wallbox.dart';

Map<String, dynamic> frame(Map<String, dynamic> sensors, Map<String, dynamic> meas) => {
      'v': 1,
      'type': 'telemetry',
      'seq': 7,
      'ts': 1794924244,
      'device': {'id': 'WB-001', 'fw': '1.6.0', 'config': {'ct': 'SCT-013-100'}, 'hw': {'measurement': 'REAL', 'currentCal': 'NOMINAL'}},
      'power': {'grid': true},
      'charging': {'state': 'IDLE', 'contactor': 'OPEN', 'rfid': 'READY', 'faults': <String>[]},
      'sensors': sensors,
      'measurements': meas,
    };

void main() {
  group('F2: app decodes INVALID + reason + per-channel detail', () {
    test('INVALID is no longer mapped to UNKNOWN', () {
      expect(SensorStatus.fromWire('INVALID'), SensorStatus.invalid);
      expect(SensorStatus.fromWire('OK'), SensorStatus.ok);
      expect(SensorStatus.fromWire('ERROR'), SensorStatus.error);
      expect(SensorStatus.fromWire('???'), SensorStatus.unknown);
    });

    test('one channel invalid keeps the other value (F1 frame from firmware 1.6.0)', () {
      final t = Esp32Codec.telemetry(
        frame({
          'voltage': 'OK',
          'current': 'INVALID',
          'invalidReason': 'I_car FLAT_AT_RAIL',
          'powerValid': false,
          'detail': {
            'voltage': {'state': 'OK', 'valid': true, 'fault': false, 'meanMv': 1775.1, 'acRmsMv': 262.5, 'factor': 869.1, 'cal': 'REFERENCE_UNVERIFIED', 'noAcBelowV': 100},
            'current': {'state': 'FLAT_AT_RAIL', 'valid': false, 'fault': false, 'meanMv': 3140, 'factor': 100, 'cal': 'NOMINAL', 'model': 'SCT-013-100', 'nominalAPerV': 100, 'noiseCutoffA': 0.4},
          },
        }, {'voltageV': 228.1, 'currentA': null, 'powerW': null, 'energyWh': 0, 'frequencyHz': 50.0, 'powerFactor': null}),
        receivedAt: DateTime(2026, 11, 17),
      );
      final s = t.status;
      expect(s.voltageSensorStatus, SensorStatus.ok);
      expect(s.currentSensorStatus, SensorStatus.invalid);
      expect(t.measurements.voltage, 228.1, reason: 'voltage stays visible');
      expect(t.measurements.current, isNull);
      expect(t.measurements.power, isNull, reason: 'power needs both channels');
      final r = s.sensors!;
      expect(r.invalidReason, 'I_car FLAT_AT_RAIL');
      expect(r.powerValid, isFalse);
      expect(r.current!.state, ChannelState.flatAtRail);
      expect(r.current!.kind, ReadingKind.disconnected);
      expect(r.current!.model, 'SCT-013-100');
      expect(r.current!.nominalAPerV, 100);
      expect(r.voltage!.kind, ReadingKind.valid);
      expect(r.voltage!.calibration, CalProvenance.referenceUnverified);
      expect(r.voltageCalibrationPending, isTrue, reason: 'F8: stale factor needs physical verification');
      expect(r.voltage!.acValue, closeTo(228.1, 0.2));
    });

    test('NO_AC and NO_LOAD are valid states, distinct from invalid and offline', () {
      final t = Esp32Codec.telemetry(
        frame({
          'voltage': 'OK',
          'current': 'OK',
          'powerValid': true,
          'detail': {
            'voltage': {'state': 'NO_AC', 'valid': true},
            'current': {'state': 'NO_LOAD', 'valid': true},
          },
        }, {'voltageV': 0, 'currentA': 0, 'powerW': 0, 'energyWh': 0}),
        receivedAt: DateTime(2026, 11, 17),
      );
      final r = t.status.sensors!;
      expect(r.voltage!.kind, ReadingKind.noAc);
      expect(r.current!.kind, ReadingKind.noLoad);
      expect(readingKindFor(online: false, channel: r.voltage), ReadingKind.offline);
      expect(readingKindFor(online: true, channel: r.voltage), ReadingKind.noAc);
      expect(ChannelState.fromWire('MIDPOINT_OUT_OF_RANGE').valid, isFalse);
      expect(ChannelState.fromWire('SOMETHING_NEW'), ChannelState.unknown);
    });

    test('older firmware (no detail) still decodes', () {
      final t = Esp32Codec.telemetry(
        frame({'voltage': 'INVALID', 'current': 'INVALID', 'invalidReason': 'V FLAT_SIGNAL'}, {'voltageV': null}),
        receivedAt: DateTime(2026, 11, 17),
      );
      expect(t.status.voltageSensorStatus, SensorStatus.invalid);
      expect(t.status.sensors!.hasDetail, isFalse);
      expect(t.status.sensors!.invalidReason, 'V FLAT_SIGNAL');
    });
  });

  group('Simulator: one channel disconnected, the other stays visible', () {
    VirtualWallbox charging() {
      final w = VirtualWallbox(config: const SimConfig(houseProfile: HouseProfile.quiet));
      w.quickStart();
      w.advanceSim(const Duration(minutes: 1));
      return w;
    }

    test('voltage sensor disconnected: current visible, voltage and power null', () {
      final w = charging();
      w.triggerAbnormal(SimAbnormal.voltageSensorDisconnected);
      w.advanceSim(const Duration(seconds: 1));
      final f = w.frame(1);
      expect(f.measurements.voltage, isNull);
      expect(f.measurements.power, isNull);
      expect(f.status.sensors!.voltage!.state, ChannelState.flatAtRail);
      expect(f.status.sensors!.powerValid, isFalse);
      expect(f.status.sensors!.current!.valid, isTrue);
      expect(f.measurements.current, isNotNull, reason: 'the current channel is not hidden');
      expect(f.origin, DataSource.sim);
    });

    test('current sensor fault: voltage visible, current null', () {
      final w = charging();
      w.triggerAbnormal(SimAbnormal.sensorFault);
      w.advanceSim(const Duration(seconds: 1));
      final f = w.frame(1);
      expect(f.measurements.current, isNull);
      expect(f.measurements.voltage, isNotNull);
      expect(f.status.sensors!.current!.fault, isTrue);
      expect(f.status.currentSensorStatus, SensorStatus.error);
      expect(w.state, isNot(ChargingStatus.charging), reason: 'sensor fault still blocks / trips charging');
    });
  });
}
