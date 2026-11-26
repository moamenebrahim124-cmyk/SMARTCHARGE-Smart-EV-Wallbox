import 'package:flutter/foundation.dart';

enum RfidResult {
  accepted('ACCEPTED'),
  denied('DENIED'),
  readerError('READER_ERROR');

  const RfidResult(this.wire);
  final String wire;
  static RfidResult fromWire(String? s) => values.firstWhere((e) => e.wire == s, orElse: () => RfidResult.readerError);
}

/// A card was presented at the wallbox reader.
@immutable
class RfidEvent {
  const RfidEvent({required this.result, required this.timestamp, this.userLabel, this.maskedUid});

  final RfidResult result;
  final DateTime timestamp;

  /// Holder name configured on the wallbox, e.g. "Alex".
  final String? userLabel;

  /// Last bytes only, e.g. "•• 4F:2A". The full UID never leaves the ESP32.
  final String? maskedUid;
}
