import 'dart:convert';
import 'dart:io';

import 'cloud_http.dart';

CloudHttp createCloudHttp() => _IoCloudHttp();

class _IoCloudHttp implements CloudHttp {
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 8);

  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) async {
    if (url.scheme != 'https' && url.host != 'localhost' && url.host != '127.0.0.1') {
      throw ArgumentError('Remote access requires HTTPS');
    }
    final req = await _client.openUrl(method, url).timeout(const Duration(seconds: 8));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (bearer != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(timeout ?? const Duration(seconds: 10));
    final text = await res.transform(utf8.decoder).join();
    Map<String, dynamic>? json;
    try {
      final d = jsonDecode(text);
      if (d is Map<String, dynamic>) json = d;
    } catch (_) {}
    return (res.statusCode, json);
  }
}
