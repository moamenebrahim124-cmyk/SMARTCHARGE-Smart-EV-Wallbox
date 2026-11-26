/// Where a telemetry record or a command comes from.
///
/// * [sim]  — the in-app virtual wallbox. Never reaches hardware.
/// * [real] — the physical ESP32 wallbox (local Wi-Fi or cloud relay).
///
/// Every telemetry frame and every command carries its origin. The physical
/// command path rejects (and logs) anything whose origin is [sim].
enum DataSource {
  sim('SIM'),
  real('REAL');

  const DataSource(this.wire);
  final String wire;

  static DataSource fromWire(String? s) => s == 'SIM' ? sim : real;
}

/// Display labels used consistently everywhere a value is shown.
enum DataLabel {
  live('LIVE'),
  simulated('SIMULATED'),
  uncalibrated('UNCALIBRATED'),
  stale('STALE'),
  offline('OFFLINE');

  const DataLabel(this.wire);
  final String wire;
}
