import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'esp32_transport.dart';

/// Preferred transport: a WebSocket served by the ESP32
/// (`ws://<host>:<port>/ws`). Push-based, ~2 Hz telemetry, low overhead.
class WebSocketTransport implements Esp32Transport {
  WebSocketTransport({required this.host, this.port = 80, this.path = '/ws'});

  final String host;
  final int port;
  final String path;

  WebSocket? _ws;
  StreamController<Map<String, dynamic>>? _ctrl;

  @override
  String get label => 'Wi-Fi · WebSocket';

  @override
  Stream<Map<String, dynamic>> get frames => _ctrl!.stream;

  @override
  Future<void> open() async {
    _ctrl = StreamController<Map<String, dynamic>>();
    final ws = await WebSocket.connect('ws://$host:$port$path').timeout(const Duration(seconds: 5));
    ws.pingInterval = const Duration(seconds: 5);
    _ws = ws;
    ws.listen(
      (data) {
        if (data is! String) return;
        try {
          final decoded = jsonDecode(data);
          if (decoded is Map<String, dynamic>) _ctrl?.add(decoded);
        } on FormatException {
          // Malformed frame: drop it; the watchdog handles silence.
        }
      },
      onDone: () => _ctrl?.close(),
      onError: (_) => _ctrl?.close(),
      cancelOnError: true,
    );
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    final ws = _ws;
    if (ws == null || ws.readyState != WebSocket.open) throw const SocketException('not connected');
    ws.add(jsonEncode(frame));
  }

  @override
  Future<void> close() async {
    await _ws?.close();
    _ws = null;
    unawaited(_ctrl?.close() ?? Future<void>.value()); // may have no listener
  }
}

/// Fallback transport for firmware without WebSocket support:
/// polls `GET /api/v1/telemetry` and posts commands to `POST /api/v1/cmd`.
/// The ack returned by the POST is injected into [frames] so the service
/// layer handles both transports identically.
class HttpPollingTransport implements Esp32Transport {
  HttpPollingTransport({required this.host, this.port = 80, this.interval = const Duration(seconds: 1)});

  final String host;
  final int port;
  final Duration interval;

  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  StreamController<Map<String, dynamic>>? _ctrl;
  Timer? _timer;
  int _failures = 0;

  @override
  String get label => 'Wi-Fi · HTTP';

  @override
  Stream<Map<String, dynamic>> get frames => _ctrl!.stream;

  Uri _uri(String p) => Uri(scheme: 'http', host: host, port: port, path: p);

  @override
  Future<void> open() async {
    _ctrl = StreamController<Map<String, dynamic>>();
    _failures = 0;
    final hello = await _get('/api/v1/hello'); // throws if unreachable
    _ctrl!.add(hello);
    _timer = Timer.periodic(interval, (_) => _poll());
  }

  Future<void> _poll() async {
    try {
      _ctrl?.add(await _get('/api/v1/telemetry'));
      _failures = 0;
    } catch (_) {
      if (++_failures >= 3) await close();
    }
  }

  Future<Map<String, dynamic>> _get(String path) async {
    final req = await _client.getUrl(_uri(path));
    final res = await req.close().timeout(const Duration(seconds: 4));
    final body = await res.transform(utf8.decoder).join();
    return jsonDecode(body) as Map<String, dynamic>;
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    final req = await _client.postUrl(_uri('/api/v1/cmd'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(frame));
    final res = await req.close().timeout(const Duration(seconds: 5));
    final body = await res.transform(utf8.decoder).join();
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) _ctrl?.add(decoded);
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    _timer = null;
    unawaited(_ctrl?.close() ?? Future<void>.value()); // may have no listener
  }
}
