/// Faults reported by the wallbox. User-facing wording lives in
/// `widgets/common/status_presentation.dart`, never here.
enum FaultCode {
  voltageSensor('VOLTAGE_SENSOR'),
  currentSensor('CURRENT_SENSOR'),
  invalidMeasurement('INVALID_MEASUREMENT'),
  contactor('CONTACTOR'),
  overcurrent('OVERCURRENT'),
  voltageOutOfRange('VOLTAGE_OUT_OF_RANGE'),
  frequencyOutOfRange('FREQUENCY_OUT_OF_RANGE'),
  rfidReader('RFID_READER'),

  /// Current while the contactor is commanded OPEN (firmware
  /// core/WeldedDetector.h: > 4 A for 5 s). Blocking, latched.
  contactorWelded('CONTACTOR_WELDED');

  const FaultCode(this.wire);
  final String wire;

  static FaultCode? fromWire(String? s) {
    for (final f in values) {
      if (f.wire == s) return f;
    }
    return null;
  }
}
