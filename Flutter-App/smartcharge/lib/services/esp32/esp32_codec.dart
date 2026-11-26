import '../../edge_ai/anomaly_status.dart';
import '../../models/models.dart';

/// SmartCharge wallbox protocol, version 1.
///
/// Every frame is a JSON object with an envelope `{"v": 1, "type": ...}`.
/// Unknown fields are ignored and unknown `type`s are dropped, so the
/// firmware can add data without breaking older apps. A breaking change
/// bumps `v`. Full specification: `docs/ESP32_PROTOCOL.md`.
///
/// Units are encoded in field names (voltageV, powerW, energyWh …) so the
/// firmware and app can never disagree about kW vs W.
abstract final class Esp32Codec {
  static const protocolVersion = 1;

  // ───────────────────────── app → wallbox ─────────────────────────

  static Map<String, dynamic> command(String id, WallboxCommand cmd, [Map<String, dynamic>? args]) => {
        'v': protocolVersion,
        'type': 'cmd',
        'id': id,
        'cmd': cmd.wire,
        if (args != null && args.isNotEmpty) 'args': args,
      };

  static Map<String, dynamic> configArgs(WallboxConfig c) => {
        'currentLimitA': ?c.currentLimitA,
        'autoStopWh': ?c.autoStopEnergyWh,
        'ct': ?c.ctModelWire,
        'name': ?c.name,
        'undervoltageStopV': ?c.undervoltageStopV,
        'undervoltageStopS': ?c.undervoltageStopS,
        'undervoltageResumeV': ?c.undervoltageResumeV,
        'undervoltageResumeS': ?c.undervoltageResumeS,
      };

  // ───────────────────────── wallbox → app ─────────────────────────

  static WallboxTelemetry telemetry(Map<String, dynamic> j, {required DateTime receivedAt}) {
    final device = _map(j['device']);
    final config = _map(device['config']);
    final power = _map(j['power']);
    final charging = _map(j['charging']);
    final sensors = _map(j['sensors']);
    final hw = _map(device['hw']);
    final lm = _map(j['loadManagement']);
    final uvCfg = config['undervoltage'] is Map ? _map(config['undervoltage']) : null;
    final uvLive = _map(power['undervoltage']);
    final link = j['link'] is Map ? _map(j['link']) : null;
    final currentCal = hw['currentCal'] as String?;
    final lmState = lm['state'] as String?;
    final lmReason = lm['reason'] as String?;
    final ts = time(j['ts'], fallback: receivedAt);
    final state = ChargingStatus.fromWire(charging['state'] as String?);
    final contactor = ContactorState.fromWire(charging['contactor'] as String?);

    final status = WallboxStatus(
      deviceId: (device['id'] as String?) ?? '—',
      name: (device['name'] as String?) ?? 'Wallbox',
      online: true,
      // fw 1.7.0 without a voltage sensor: grid = null, gridMeasured = false.
      gridAvailable: (power['grid'] as bool?) ?? (power['gridMeasured'] == false),
      charging: state == ChargingStatus.charging && contactor == ContactorState.closed,
      contactorState: contactor,
      rfidState: RfidState.fromWire(charging['rfid'] as String?),
      backupActive: (power['backup'] as bool?) ?? false,
      voltageSensorStatus: SensorStatus.fromWire(sensors['voltage'] as String?),
      currentSensorStatus: SensorStatus.fromWire(sensors['current'] as String?),
      firmwareVersion: (device['fw'] as String?) ?? '—',
      wifiRssi: (device['rssi'] as num?)?.toInt(),
      uptime: device['uptimeS'] is num ? Duration(seconds: (device['uptimeS'] as num).toInt()) : null,
      currentLimitA: _d(config['currentLimitA']),
      ctModel: config['ct'] == null ? null : CtModel.fromWire(config['ct'] as String?),
      authId: charging['authId'] as String?,
      bootId: device['bootId'] as String?,
      currentCalibrated: currentCal == null ? null : currentCal == 'REFERENCE',
      demoMode: (device['demo'] as bool?) ?? false,
      loadManagementNote: lmState == null ? null : (lmReason == null ? lmState : '$lmState — $lmReason'),
      measurementSource: (hw['measurement'] as String?) ?? (device['source'] as String?),
      autoStopWh: _d(config['autoStopWh']),
      undervoltage: uvCfg == null
          ? null
          : UndervoltageInfo(
              stopBelowV: _d(uvCfg['stopBelowV']) ?? 195,
              stopAfterS: (uvCfg['stopAfterS'] as num?)?.toInt() ?? 10,
              resumeAtV: _d(uvCfg['resumeAtV']) ?? 200,
              resumeAfterS: (uvCfg['resumeAfterS'] as num?)?.toInt() ?? 30,
              phase: (uvLive['phase'] as String?) ?? 'OK',
              pausedByUndervoltage: (uvLive['pausedByUV'] as bool?) ?? false,
            ),
      deviceLink: link?['state'] as String?,
      offlineBufferSamples: (_map(link?['buffer'])['samples'] as num?)?.toInt(),
      sensors: SensorReport.fromJson(j['sensors']),
      relayMode: hw['relay'] as String?,
      relayOutputOn: switch (hw['relayOutput']) { 'ON' => true, 'OFF' => false, _ => null },
      relayBlock: hw['relayBlock'] as String?,
      gridMeasured: power['gridMeasured'] != false,
    );

    final faults = <FaultCode>{
      for (final f in (charging['faults'] as List?) ?? const [])
        ?FaultCode.fromWire(f as String?),
    };

    final sessionJson = j['session'];
    return WallboxTelemetry(
      status: status,
      chargingStatus: state,
      measurements: measurements(_map(j['measurements']), ts),
      activeSession: sessionJson is Map<String, dynamic> ? session(sessionJson, receivedAt: receivedAt) : null,
      faults: faults,
      sequence: (j['seq'] as num?)?.toInt() ?? 0,
      // Frames decoded here always come from the physical wallbox (even a
      // build whose meter reports SIMULATED values is still REAL hardware).
      origin: DataSource.real,
      anomaly: AnomalyStatus.fromJson(j['anomaly']),
    );
  }

  static ElectricalMeasurements measurements(Map<String, dynamic> m, DateTime ts) => ElectricalMeasurements(
        timestamp: ts,
        voltage: _d(m['voltageV']),
        current: _d(m['currentA']),
        power: _d(m['powerW']),
        energy: _d(m['energyWh']),
        frequency: _d(m['frequencyHz']),
        powerFactor: _d(m['powerFactor']),
      );

  static ChargingSession session(Map<String, dynamic> s, {required DateTime receivedAt}) {
    final start = time(s['start'], fallback: ago(s['startAgoS'], receivedAt));
    final endRaw = s['end'];
    final profile = <PowerSample>[];
    final p = s['profile'];
    if (p is Map<String, dynamic>) {
      final t0 = time(p['t0'], fallback: ago(p['t0AgoS'], start));
      final dt = Duration(milliseconds: (((p['dtS'] as num?) ?? 60) * 1000).round());
      final w = (p['w'] as List?) ?? const [];
      for (var i = 0; i < w.length; i++) {
        profile.add(PowerSample(t0.add(dt * i), (w[i] as num).toDouble()));
      }
    }
    return ChargingSession(
      sessionId: (s['id'] as String?) ?? '—',
      startTime: start,
      endTime: endRaw == null ? null : time(endRaw, fallback: ago(s['endAgoS'], receivedAt)),
      energyWh: _d(s['energyWh']) ?? 0,
      averagePowerW: _d(s['avgPowerW']) ?? 0,
      peakPowerW: _d(s['peakPowerW']) ?? 0,
      authenticationMethod: AuthenticationMethod.fromWire(s['auth'] as String?),
      userLabel: s['user'] as String?,
      finalStatus: SessionFinalStatus.fromWire((s['status'] as String?) ?? (endRaw == null ? 'ACTIVE' : 'COMPLETED')),
      averageVoltage: _d(s['avgV']),
      averageCurrent: _d(s['avgA']),
      averagePowerFactor: _d(s['avgPf']),
      averageFrequency: _d(s['avgHz']),
      powerProfile: profile,
      energyMeasured: s['energyWh'] != null || !s.containsKey('energyWh'),
    );
  }

  static SystemEvent event(Map<String, dynamic> e, {required DateTime receivedAt}) => SystemEvent(
        eventId: (e['id'] as String?) ?? 'E-${receivedAt.microsecondsSinceEpoch}',
        timestamp: time(e['ts'], fallback: ago(e['agoS'], receivedAt)),
        type: SystemEventType.fromWire(e['kind'] as String?),
        severity: EventSeverity.fromWire(e['severity'] as String?),
        message: (e['msg'] as String?) ?? '',
      );

  static RfidEvent rfid(Map<String, dynamic> r, {required DateTime receivedAt}) => RfidEvent(
        result: RfidResult.fromWire(r['result'] as String?),
        timestamp: time(r['ts'], fallback: receivedAt),
        userLabel: r['user'] as String?,
        maskedUid: r['uid'] as String?,
      );

  static CommandResult ack(Map<String, dynamic> a) => (a['ok'] as bool? ?? false)
      ? const CommandResult.ok()
      : CommandResult.rejected(CommandRejection.fromWire(a['reason'] as String?));

  /// The ESP32 sends Unix time in **seconds** (NTP-synced) or ms. Without
  /// NTP (e.g. running as its own access point) it sends 0 / uptime, which
  /// is not a plausible wall-clock time — then the receive time is used.
  static DateTime time(Object? raw, {required DateTime fallback}) {
    if (raw is! num || raw <= 0) return fallback;
    final v = raw.toDouble();
    if (v > 1e12) return DateTime.fromMillisecondsSinceEpoch(v.round());
    if (v > 1.5e9) return DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
    return fallback;
  }

  /// Relative fallback used when the wallbox has no wall clock (no NTP):
  /// the firmware also sends how many seconds ago the instant was.
  static DateTime ago(Object? seconds, DateTime receivedAt) =>
      seconds is num ? receivedAt.subtract(Duration(milliseconds: (seconds * 1000).round())) : receivedAt;

  static double? _d(Object? v) => v is num ? v.toDouble() : null;
  static Map<String, dynamic> _map(Object? v) => v is Map<String, dynamic> ? v : const {};
}
