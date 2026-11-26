/// Charging state machine as reported by the ESP32 (the ESP32 owns it;
/// the app only mirrors it).
///
/// Note: this wallbox switches a plain AC outlet through a contactor and has
/// no IEC 61851 control-pilot, so it cannot detect a plugged-in vehicle.
/// "Vehicle drawing current" is inferred from the measured RMS current.
enum ChargingStatus {
  /// Wallbox available, no active authorization.
  idle('IDLE'),

  /// A start was requested — waiting for an RFID card at the wallbox.
  authenticationRequired('AUTH_REQUIRED'),

  /// Card presented, being validated by the ESP32.
  authenticating('AUTHENTICATING'),

  /// Authorized; contactor open; waiting for START_CHARGING.
  ready('READY'),

  /// Contactor closed and the vehicle is drawing current.
  charging('CHARGING'),

  /// Session still authorized but contactor open (paused by user, or the
  /// vehicle stopped drawing current).
  paused('PAUSED'),

  /// Household AC lost. Contactor de-energized. Electronics on backup.
  gridOff('GRID_OFF'),

  /// A fault prevents charging.
  fault('FAULT'),

  /// Session ended normally.
  completed('COMPLETED');

  const ChargingStatus(this.wire);
  final String wire;

  static ChargingStatus fromWire(String? s) =>
      ChargingStatus.values.firstWhere((e) => e.wire == s, orElse: () => ChargingStatus.fault);

  bool get isSessionActive => this == charging || this == paused || this == ready;
  bool get isEnergized => this == charging;
}
