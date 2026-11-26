/// Single source of truth for product identity. Rebrand here.
abstract final class Brand {
  static const name = 'SMARTCHARGE';
  static const displayName = 'SmartCharge';
  static const tagline = 'Intelligent EV Charging';
  static const appVersion = '1.7.0';
}

/// Fixed electrical characteristics of this wallbox build.
///
/// These describe the hardware, not user preferences. The ESP32 reports its
/// own values in `device.hardware`; these are used as defaults and by the
/// simulator.
abstract final class HardwareSpec {
  static const double nominalVoltage = 230.0;
  static const double nominalFrequency = 50.0;

  /// Rating of the MCB (bticino FA811C25, C25) and the contactor in the EV power path.
  static const double protectiveDeviceRatingA = 25.0;

  /// Allowed range for the software current cutoff enforced by the ESP32.
  static const double minCurrentLimitA = 6.0;
  static const double maxCurrentLimitA = 25.0;
  static const double defaultCurrentLimitA = 20.0;

  /// Supply voltage limits used by the firmware (Run 6, user-confirmed).
  /// Low end = undervoltage stop threshold: charging pauses below 195 V for
  /// 10 s and resumes at >= 200 V for 30 s (configurable on the wallbox, always
  /// above the 190 V VA-Protector trip). High end: overvoltage fault > 253 V.
  static const double voltageLow = 195.0;
  static const double voltageHigh = 253.0;
  static const double undervoltageResumeV = 200.0;
  static const double vaProtectorUndervoltageV = 190.0;
  static const double frequencyLow = 49.5;
  static const double frequencyHigh = 50.5;
}
