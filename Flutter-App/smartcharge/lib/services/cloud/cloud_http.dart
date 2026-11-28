/// Minimal JSON-over-HTTPS client used by the remote (cloud relay) service.
/// Implemented with dart:io on mobile/desktop; unsupported on the web build.
abstract class CloudHttp {
  /// Returns (status code, decoded JSON body or null). Never throws for HTTP
  /// errors; throws only for network failures.
  /// [timeout] bounds the whole request (default 10 s); the AI agent needs longer.
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout});
}

/// Which backend addresses the app may use (same rule as the firmware's net/LanUrl.h):
/// * `https://` to any host (internet backend);
/// * `http://` ONLY to localhost or a private LAN IPv4 (10/8, 172.16/12, 192.168/16) —
///   the demo/defense laptop backend on the same Wi-Fi. Not encrypted: private Wi-Fi only.
bool isAllowedCloudUri(Uri? u) {
  if (u == null || u.host.isEmpty) return false;
  if (u.scheme == 'https') return true;
  if (u.scheme != 'http') return false;
  return u.host == 'localhost' || u.host == '127.0.0.1' || isPrivateLanIpv4(u.host);
}

bool isPrivateLanIpv4(String host) {
  final p = host.split('.');
  if (p.length != 4) return false;
  final o = <int>[];
  for (final s in p) {
    if (s.isEmpty || s.length > 3 || !RegExp(r'^[0-9]+$').hasMatch(s)) return false;
    final v = int.parse(s);
    if (v > 255) return false;
    o.add(v);
  }
  return o[0] == 10 || (o[0] == 172 && o[1] >= 16 && o[1] <= 31) || (o[0] == 192 && o[1] == 168);
}
