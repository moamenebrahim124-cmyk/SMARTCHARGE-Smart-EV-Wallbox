import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/esp32/esp32_codec.dart';

void main() {
  final now = DateTime(2026, 9, 29, 20);

  test('decodes a v1 telemetry frame into typed models', () {
    final frame = jsonDecode('''
    {
      "v": 1, "type": "telemetry", "seq": 1842, "ts": 1727000000,
      "device": {"id": "WB-001", "name": "Garage Wallbox", "fw": "0.9.4", "rssi": -58, "uptimeS": 94380,
                 "source": "SIMULATED", "hw": {"measurement": "SIMULATED", "contactor": "SIMULATED", "rfid": "MFRC522"},
                 "config": {"currentLimitA": 20, "autoStopWh": 0, "ct": "SCT-013-030"}},
      "power": {"grid": true, "backup": false},
      "charging": {"state": "CHARGING", "contactor": "CLOSED", "rfid": "AUTHENTICATED", "faults": ["RFID_READER", "BOGUS"]},
      "sensors": {"voltage": "OK", "current": "OK"},
      "measurements": {"voltageV": 230.4, "currentA": 15.92, "powerW": 3632.1, "energyWh": 4820,
                       "frequencyHz": 50.01, "powerFactor": 0.991},
      "session": {"id": "S-02415", "start": 1726996400, "energyWh": 4820, "avgPowerW": 3610,
                  "peakPowerW": 3702, "auth": "RFID", "user": "Owner"}
    }''') as Map<String, dynamic>;

    final t = Esp32Codec.telemetry(frame, receivedAt: now);
    expect(t.sequence, 1842);
    expect(t.chargingStatus, ChargingStatus.charging);
    expect(t.status.deviceId, 'WB-001');
    expect(t.status.charging, isTrue);
    expect(t.status.contactorState, ContactorState.closed);
    expect(t.status.ctModel, CtModel.sct013_030);
    expect(t.status.uptime, const Duration(seconds: 94380));
    expect(t.faults, {FaultCode.rfidReader}); // unknown codes ignored
    expect(t.measurements.power, 3632.1);
    expect(t.measurements.timestamp, DateTime.fromMillisecondsSinceEpoch(1727000000 * 1000));
    expect(t.activeSession!.isActive, isTrue);
    expect(t.activeSession!.userLabel, 'Owner');
  });

  test('firmware 1.7 coil relay fields decode; older frames give null', () {
    Map<String, dynamic> f(Map<String, dynamic> hw) => {
          'v': 1,
          'type': 'telemetry',
          'device': {'id': 'WB-001', 'hw': hw},
          'charging': {'state': 'IDLE', 'contactor': 'OPEN'},
        };
    final off = Esp32Codec.telemetry(f({'relay': 'DISABLED', 'relayOutput': 'OFF', 'relayBlock': 'HW_DISABLED'}), receivedAt: now).status;
    expect(off.relayMode, 'DISABLED');
    expect(off.relayOutputOn, isFalse);
    expect(off.relayBlock, 'HW_DISABLED');
    expect(relayModeLabel(off.relayMode), contains('GPIO12 held LOW'));
    final on = Esp32Codec.telemetry(f({'relay': 'GPIO12', 'relayOutput': 'ON', 'relayBlock': 'NONE'}), receivedAt: now).status;
    expect(on.relayOutputOn, isTrue);
    final old = Esp32Codec.telemetry(f({'measurement': 'REAL'}), receivedAt: now).status;
    expect(old.relayMode, isNull);
    expect(old.relayOutputOn, isNull);
    expect(relayModeLabel(null), 'Not reported');
  });

  test('no voltage sensor (fw 1.7.0): grid not measured, voltage NOT_INSTALLED, energy unavailable — never fabricated', () {
    final t = Esp32Codec.telemetry({
      'v': 1,
      'type': 'telemetry',
      'device': {'id': 'WB-001', 'hw': {'measurement': 'REAL', 'voltageSensor': 'NOT_INSTALLED'}},
      'power': {'grid': null, 'gridMeasured': false, 'backup': false},
      'charging': {'state': 'CHARGING', 'contactor': 'CLOSED'},
      'sensors': {'voltage': 'NOT_INSTALLED', 'current': 'OK'},
      'measurements': {'voltageV': null, 'currentA': 9.8, 'powerW': null, 'energyWh': null},
      'session': {'id': 'S1', 'start': 1727000000, 'energyWh': null, 'avgPowerW': null, 'peakPowerW': null, 'auth': 'RFID'},
    }, receivedAt: now);
    expect(t.status.gridMeasured, isFalse);
    expect(t.status.gridLabel, contains('Not measured'));
    expect(t.status.voltageSensorStatus, SensorStatus.notInstalled);
    expect(t.measurements.voltage, isNull);
    expect(t.measurements.power, isNull);
    expect(t.measurements.current, 9.8);
    expect(t.activeSession!.energyMeasured, isFalse);
    expect(CommandRejection.fromWire('MIN_SWITCH_INTERVAL'), CommandRejection.minSwitchInterval);
  });

  test('fw 1.7.1 no mains: voltage NO_AC 0 V, grid "No AC", no power, never the scaled noise value', () {
    final t = Esp32Codec.telemetry({
      'v': 1,
      'type': 'telemetry',
      'device': {'id': 'WB-001', 'fw': '1.7.1', 'hw': {'measurement': 'REAL', 'voltageSensor': 'ZMPT101B'}},
      'power': {'grid': false, 'gridMeasured': true},
      'charging': {'state': 'GRID_OFF', 'contactor': 'OPEN'},
      'sensors': {
        'voltage': 'OK',
        'current': 'OK',
        'detail': {
          'voltage': {'state': 'NO_AC', 'valid': true, 'mains': 'BELOW_THRESHOLD', 'noiseEquivalentV': 118.0},
          'current': {'state': 'OK', 'valid': true},
        },
      },
      'measurements': {'voltageV': 0, 'currentA': 9.3, 'powerW': 0, 'energyWh': 0, 'frequencyHz': null},
    }, receivedAt: now);
    expect(t.status.gridAvailable, isFalse);
    expect(t.status.gridMeasured, isTrue);
    expect(t.status.gridLabel, 'No AC');
    expect(t.measurements.voltage, 0);
    expect(t.measurements.power, 0);
    expect(t.measurements.frequency, isNull);
    expect(t.status.sensors?.voltage?.state, ChannelState.noAc);
  });

  test('older frames: grid measured, session energy measured', () {
    final t = Esp32Codec.telemetry({
      'v': 1,
      'type': 'telemetry',
      'power': {'grid': true},
      'charging': {'state': 'CHARGING', 'contactor': 'CLOSED'},
      'session': {'id': 'S1', 'start': 1727000000, 'energyWh': 1200, 'auth': 'RFID'},
    }, receivedAt: now);
    expect(t.status.gridMeasured, isTrue);
    expect(t.status.gridAvailable, isTrue);
    expect(t.activeSession!.energyMeasured, isTrue);
  });

  test('missing measurements decode as null, never as zero', () {
    final t = Esp32Codec.telemetry({
      'v': 1,
      'type': 'telemetry',
      'charging': {'state': 'FAULT'},
      'sensors': {'voltage': 'ERROR', 'current': 'OK'},
      'measurements': {'currentA': 0.0},
    }, receivedAt: now);
    expect(t.measurements.voltage, isNull);
    expect(t.measurements.power, isNull);
    expect(t.measurements.current, 0.0);
    expect(t.status.voltageSensorStatus, SensorStatus.error);
  });

  test('implausible timestamps (no NTP) fall back to receive time', () {
    expect(Esp32Codec.time(12345, fallback: now), now);
    expect(Esp32Codec.time(null, fallback: now), now);
  });

  test('encodes commands with id and versioned envelope', () {
    final f = Esp32Codec.command('c-7', WallboxCommand.setConfig,
        Esp32Codec.configArgs(const WallboxConfig(currentLimitA: 16)));
    expect(f, {
      'v': 1,
      'type': 'cmd',
      'id': 'c-7',
      'cmd': 'SET_CONFIG',
      'args': {'currentLimitA': 16.0},
    });
  });

  test('acks map to typed rejections', () {
    final r = Esp32Codec.ack({'type': 'ack', 'id': 'c-1', 'ok': false, 'reason': 'GRID_UNAVAILABLE'});
    expect(r.ok, isFalse);
    expect(r.rejection, CommandRejection.gridUnavailable);
  });

  test('decodes compact session power profile', () {
    final s = Esp32Codec.session({
      'id': 'S-1',
      'start': 1727000000,
      'end': 1727000180,
      'energyWh': 150,
      'status': 'GRID_LOSS',
      'profile': {'t0': 1727000000, 'dtS': 60, 'w': [0, 3600, 3610, 3605]},
    }, receivedAt: now);
    expect(s.finalStatus, SessionFinalStatus.gridLoss);
    expect(s.powerProfile, hasLength(4));
    expect(s.powerProfile[2].time.difference(s.startTime), const Duration(minutes: 2));
  });

  test('without NTP, relative ages reconstruct session times', () {
    final s = Esp32Codec.session({'id': 'S-9', 'start': 0, 'startAgoS': 600, 'durationS': 600, 'energyWh': 360}, receivedAt: now);
    expect(s.startTime, now.subtract(const Duration(minutes: 10)));
    expect(s.duration(now), const Duration(minutes: 10));
    final e = Esp32Codec.event({'id': 'E-1', 'ts': 0, 'agoS': 5, 'kind': 'GRID_LOST'}, receivedAt: now);
    expect(e.timestamp, now.subtract(const Duration(seconds: 5)));
  });

  test('fw v1.8.0 no-load contactor test build: device.demo marks the status (app shows NO-LOAD banner)', () {
    Map<String, dynamic> f(Map<String, dynamic> device) => {
          'v': 1,
          'type': 'telemetry',
          'device': {'id': 'WB-001', 'fw': '1.8.0', ...device, 'hw': {'relay': 'GPIO12_DEMO'}},
          'charging': {'state': 'CHARGING', 'contactor': 'CLOSED'},
        };
    expect(Esp32Codec.telemetry(f({'demo': true}), receivedAt: now).status.demoMode, isTrue);
    expect(Esp32Codec.telemetry(f({}), receivedAt: now).status.demoMode, isFalse);
  });
  test('fw v1.8.0 CT: below the gate the app gets 0.0 A; idle floor > 1.0 A -> "Calibration required"', () {
    Map<String, dynamic> f(Map<String, dynamic> meas, Map<String, dynamic> cur) => {
          'v': 1,
          'type': 'telemetry',
          'device': {'id': 'WB-001', 'fw': '1.8.0'},
          'charging': {'state': 'IDLE', 'contactor': 'OPEN'},
          'measurements': meas,
          'sensors': {
            'current': 'OK',
            'detail': {'current': cur},
          },
        };
    final below = Esp32Codec.telemetry(
        f({'voltageV': 228.0, 'currentA': 0.0, 'powerW': 0.0, 'currentBelowNoiseFloor': true},
            {'state': 'BELOW_NOISE_FLOOR', 'rawA': 0.62, 'filteredA': 0.08, 'calibrationRequired': false}),
        receivedAt: now);
    expect(below.measurements.current, 0.0);
    expect(below.status.sensors?.current?.calibrationRequired, isFalse);
    final cal = Esp32Codec.telemetry(
        f({'voltageV': 228.0, 'currentA': null, 'currentCalibrationRequired': true},
            {'state': 'OK', 'calibrationRequired': true}),
        receivedAt: now);
    expect(cal.measurements.current, isNull);
    expect(cal.status.sensors?.current?.calibrationRequired, isTrue);
  });
}
