import 'package:flutter/foundation.dart';

/// App ↔ ESP32 communication link (distinct from the wallbox's own health).
enum LinkPhase {
  disconnected,
  connecting,
  connected,

  /// Connected but telemetry stopped arriving (communication timeout).
  stale,

  /// Could not reach the wallbox; will retry.
  unreachable,
}

@immutable
class LinkState {
  const LinkState(this.phase, {this.transport = '', this.lastFrameAt, this.retryIn});

  final LinkPhase phase;

  /// Human label e.g. "Simulator", "Wi-Fi · WebSocket".
  final String transport;
  final DateTime? lastFrameAt;
  final Duration? retryIn;

  bool get isLive => phase == LinkPhase.connected;

  static const initial = LinkState(LinkPhase.disconnected);
}
