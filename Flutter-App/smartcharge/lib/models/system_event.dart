import 'package:flutter/foundation.dart';

enum EventSeverity {
  info('INFO'),
  success('SUCCESS'),
  warning('WARNING'),
  critical('CRITICAL');

  const EventSeverity(this.wire);
  final String wire;
  static EventSeverity fromWire(String? s) => values.firstWhere((e) => e.wire == s, orElse: () => EventSeverity.info);
}

enum SystemEventType {
  gridLost('GRID_LOST'),
  gridRestored('GRID_RESTORED'),
  chargingStarted('CHARGING_STARTED'),
  chargingStopped('CHARGING_STOPPED'),
  chargingPaused('CHARGING_PAUSED'),
  sessionCompleted('SESSION_COMPLETED'),
  rfidAccepted('RFID_ACCEPTED'),
  rfidDenied('RFID_DENIED'),
  faultRaised('FAULT_RAISED'),
  faultCleared('FAULT_CLEARED'),
  linkLost('LINK_LOST'),
  linkRestored('LINK_RESTORED'),
  configChanged('CONFIG_CHANGED'),
  info('INFO');

  const SystemEventType(this.wire);
  final String wire;
  static SystemEventType fromWire(String? s) => values.firstWhere((e) => e.wire == s, orElse: () => SystemEventType.info);
}

@immutable
class SystemEvent {
  const SystemEvent({
    required this.eventId,
    required this.timestamp,
    required this.type,
    required this.severity,
    required this.message,
  });

  final String eventId;
  final DateTime timestamp;
  final SystemEventType type;
  final EventSeverity severity;

  /// Already user-facing. Never a raw exception string.
  final String message;
}
