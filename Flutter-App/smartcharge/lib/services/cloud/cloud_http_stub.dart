import 'cloud_http.dart';

CloudHttp createCloudHttp() => _Unsupported();

class _Unsupported implements CloudHttp {
  @override
  Future<(int, Map<String, dynamic>?)> request(String method, Uri url, {String? bearer, Map<String, dynamic>? body, Duration? timeout}) =>
      throw UnsupportedError('Remote access is not available in the web build');
}
