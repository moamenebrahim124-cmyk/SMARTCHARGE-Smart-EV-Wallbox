import 'esp32_transport.dart';

// Platforms without dart:io (web preview builds) cannot open raw sockets to
// the ESP32. The simulator remains fully functional there.

class WebSocketTransport implements Esp32Transport {
  WebSocketTransport({required String host, int port = 80});
  @override
  String get label => 'Wi-Fi · WebSocket';
  @override
  Stream<Map<String, dynamic>> get frames => const Stream.empty();
  @override
  Future<void> open() => Future.error(UnsupportedError('ESP32 link requires a mobile/desktop build'));
  @override
  Future<void> send(Map<String, dynamic> frame) async {}
  @override
  Future<void> close() async {}
}

class HttpPollingTransport extends WebSocketTransport {
  HttpPollingTransport({required super.host, super.port});
  @override
  String get label => 'Wi-Fi · HTTP';
}
