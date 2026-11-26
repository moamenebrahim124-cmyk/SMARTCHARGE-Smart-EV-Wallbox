import '../models/models.dart';

/// The only contract the UI/state layer knows about.
///
/// Implementations:
/// * `MockWallboxService`  – physics-based simulator for UI development.
/// * `Esp32WallboxService` – the physical wallbox over local Wi-Fi.
///
/// The service never decides whether charging is allowed; it forwards
/// commands and reports what the ESP32 says. The ESP32 is the authority for
/// both measurement and control (relay → contactor).
abstract class WallboxService {
  /// Human label for the transport, e.g. "Simulator" or "Wi-Fi · WebSocket".
  String get transportLabel;

  /// App ↔ wallbox link state.
  Stream<LinkState> get link;

  /// Consistent snapshots (status + state + measurements), ~2 Hz.
  Stream<WallboxTelemetry> get telemetry;

  /// Discrete, user-relevant events (grid lost, card accepted, …).
  Stream<SystemEvent> get events;

  /// Card presentations at the wallbox reader.
  Stream<RfidEvent> get rfidEvents;

  Future<void> connect();
  Future<void> disconnect();

  /// Put the wallbox into "tap your card" mode.
  Future<CommandResult> requestAuthorization();
  Future<CommandResult> cancelAuthorization();

  /// Ask the ESP32 to close the contactor. It validates grid, sensors,
  /// authorization and faults before acting.
  /// START for the authorization identified by [authId] (from ACCESS_GRANTED).
  Future<CommandResult> startCharging({String? authId});
  Future<CommandResult> stopCharging();
  Future<CommandResult> pauseCharging();
  Future<CommandResult> resumeCharging();
  Future<CommandResult> clearFaults();
  Future<CommandResult> updateConfig(WallboxConfig config);

  /// Most recent sessions first. Profiles may be omitted for list views.
  Future<List<ChargingSession>> fetchSessions({int limit = 50});

  /// Single session including its downsampled power profile.
  Future<ChargingSession?> fetchSession(String sessionId);

  Future<List<SystemEvent>> fetchEvents({int limit = 50});

  Future<void> dispose();
}

/// The physical command path: services that can reach the real wallbox
/// (ESP32 over Wi-Fi, cloud relay). Every command goes through [execute],
/// which REJECTS and logs any request whose origin is SIM before anything is
/// sent. The simulator package never imports an implementation of this.
abstract interface class PhysicalCommandPort {
  Future<CommandResult> execute(CommandRequest request);
}

/// Load a simulated vehicle tries to draw while the contactor is closed.
enum VehicleLoad { idle, normal, high }

/// Extra controls exposed only by simulators. The UI feature-detects this
/// (`service is SimulationControl`) to show the developer panel; production
/// code paths never depend on it.
abstract interface class SimulationControl {
  VehicleLoad get vehicleLoad;
  void setVehicleLoad(VehicleLoad load);
  void cutGrid();
  void restoreGrid();
  void injectFault(FaultCode fault);
  void clearInjectedFaults();

  /// Simulate a Wi-Fi drop / communication timeout.
  void dropLink(Duration duration);

  /// Simulate a card tapped on the wallbox reader.
  void presentCard({required bool valid});
}
