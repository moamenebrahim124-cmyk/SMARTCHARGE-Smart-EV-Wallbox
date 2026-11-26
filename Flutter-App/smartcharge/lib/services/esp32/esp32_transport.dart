/// A bidirectional JSON frame pipe to the ESP32. The protocol above it is
/// identical for every transport.
abstract class Esp32Transport {
  String get label;

  /// Incoming decoded frames. Completes (onDone) when the link drops.
  Stream<Map<String, dynamic>> get frames;

  Future<void> open();
  Future<void> send(Map<String, dynamic> frame);
  Future<void> close();
}
