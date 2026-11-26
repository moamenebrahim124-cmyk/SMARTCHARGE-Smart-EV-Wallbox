/// Minimal JSON-over-HTTPS client used by the remote (cloud relay) service.
/// Implemented with dart:io on mobile/desktop; unsupported on the web build.
abstract class CloudHttp {
  /// Returns (status code, decoded JSON body or null). Never throws for HTTP
  /// errors; throws only for network failures.
  /// [timeout] bounds the whole request (default 10 s); the AI agent needs longer.
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout});
}
