import 'package:flutter/foundation.dart';

import '../../models/models.dart';

/// One command the physical path refused because of its origin.
@immutable
class RejectedCommand {
  const RejectedCommand({required this.at, required this.request, required this.path});
  final DateTime at;
  final CommandRequest request;

  /// Which physical path refused it, e.g. "ESP32 Wi-Fi" or "Cloud relay".
  final String path;

  @override
  String toString() => '[cmd] REJECTED ${request.command.wire} origin=${request.origin.wire} path=$path';
}

/// Gate in front of every physical command path (ESP32 local, cloud relay).
///
/// Only REAL-origin commands pass. A SIM-origin command is rejected BEFORE
/// any byte is sent to a transport, and the rejection is logged here (and to
/// the debug console). This complements the structural isolation: the
/// simulator package has no import path to this file or to the physical
/// services at all.
class PhysicalCommandGate {
  PhysicalCommandGate._();

  static const _max = 100;
  static final List<RejectedCommand> _log = [];

  /// Most recent rejections, oldest first.
  static List<RejectedCommand> get rejections => List.unmodifiable(_log);

  @visibleForTesting
  static void clearLog() => _log.clear();

  /// null = allowed; otherwise the rejection to return to the caller.
  static CommandResult? check(CommandRequest request, {required String path}) {
    if (request.origin == DataSource.real) return null;
    final r = RejectedCommand(at: DateTime.now(), request: request, path: path);
    _log.add(r);
    if (_log.length > _max) _log.removeAt(0);
    debugPrint(r.toString());
    return const CommandResult.rejected(CommandRejection.simOriginRejected);
  }
}
