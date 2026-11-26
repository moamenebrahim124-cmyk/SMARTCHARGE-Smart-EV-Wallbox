import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../ai/offline_ai.dart';
import '../../ai/smartcharge_ai.dart';
import '../../assistant/assistant_controller.dart';
import '../../assistant/intent_source.dart';
import '../../assistant/local_intent_source.dart';
import '../../assistant/sim_bridge.dart';
import '../../edge_ai/anomaly_feed.dart';
import '../../forecast/monthly_forecast.dart';
import '../../services/cloud/cloud.dart';
import '../../services/esp32/transports.dart';
import '../../services/esp32/esp32_wallbox_service.dart';
import '../../services/wallbox_service.dart';
import '../../simulator/sim_config.dart';
import '../../simulator/virtual_wallbox_service.dart';
import '../../state/app_settings.dart';
import '../../state/cost_tracker.dart';
import '../../state/local_missions.dart';
import '../../state/measurement_history.dart';
import '../../state/mission_control.dart';
import '../../state/planner.dart';
import '../../state/wallbox_controller.dart';
import '../../twin/twin_lab.dart';
import '../../twin/twin_run.dart';

/// Composition root. The only place that knows concrete service classes.
class AppServices {
  AppServices._(this.settings, this.history, this.wallbox, this.cost, this.missionControl, this.twinLab, this.planner, this.assistant,
      this.anomalyFeed, this.ai, this.twinRun, this.localMissions);

  final AppSettings settings;
  final MeasurementHistory history;
  final WallboxController wallbox;
  final CostTracker cost;
  final MissionControlState missionControl;
  final TwinLabState twinLab;
  final PlannerState planner;
  final AssistantController assistant;

  /// Edge-AI anomaly view (Run 3): device telemetry or the SIM replay. Read-only.
  final AnomalyFeed anomalyFeed;

  /// Gemini (backend agent, ≤ 8 s) with the on-device Offline AI fallback (Demo Mode).
  final SmartChargeAi ai;

  /// Live "Run in Simulation" of Twin plans on the VIRTUAL wallbox only.
  final TwinRunController twinRun;

  /// Missions created offline ("validated locally"), run on the virtual wallbox.
  final LocalMissionStore localMissions;

  static Future<AppServices> bootstrap() async {
    final settings = await AppSettings.load();
    final history = MeasurementHistory();
    final wallbox = WallboxController(history: history, settings: settings);
    final cost = CostTracker(settings: settings, wallbox: wallbox, prefs: await SharedPreferences.getInstance())..start();
    final missionControl = MissionControlState(settings: settings, http: createCloudHttp(), cost: cost);
    final ai = SmartChargeAi(gemini: missionControl.askGemini);
    final twinLab = TwinLabState(settings: settings, wallbox: wallbox, cost: cost, missionControl: missionControl, ai: ai);
    // The run receives ONLY the virtual wallbox control (null outside Simulation).
    final twinRun = TwinRunController(
      control: () => wallbox.service is VirtualWallboxControl ? wallbox.service as VirtualWallboxControl : null,
      ai: ai,
    );
    final localMissions = LocalMissionStore(run: twinRun);
    final planner = PlannerState(settings: settings, http: createCloudHttp(), missionControl: missionControl, localMissions: localMissions);
    final assistant = _assistant(settings, wallbox, ai, cost);
    final anomalyFeed = AnomalyFeed(device: wallbox.anomaly);
    return AppServices._(settings, history, wallbox, cost, missionControl, twinLab, planner, assistant, anomalyFeed, ai, twinRun, localMissions);
  }

  /// AI charging assistant (Run 2): Gemini runs on the backend (key never in
  /// the app); plans run ONLY on the virtual wallbox. It receives the
  /// Simulator control, never the controller or a physical service.
  static AssistantController _assistant(AppSettings settings, WallboxController wallbox, SmartChargeAi ai, CostTracker cost) {
    final http = createCloudHttp();
    VirtualWallboxControl? sim() => wallbox.service is VirtualWallboxControl ? wallbox.service as VirtualWallboxControl : null;
    return AssistantController(
      // Gemini (backend) when paired and configured; otherwise the offline
      // rule-based parser (2026-11-17), so goals work without a key or network.
      intents: FallbackIntentSource(
        primary: CloudIntentSource(
          paired: () => (settings.cloudToken ?? '').isNotEmpty && settings.cloudUrl.isNotEmpty,
          post: (body) {
            final base = Uri.parse(settings.cloudUrl);
            final url = base.replace(path: '${base.path.replaceAll(RegExp(r'/$'), '')}/api/app/assistant');
            return http.request('POST', url, bearer: settings.cloudToken, body: body, timeout: const Duration(seconds: 30));
          },
        ),
      ),
      simulator: sim,
      // Free-form questions: Gemini (≤ 8 s) → Offline AI, grounded on the current (simulated) readings.
      answerer: (q) {
        final s = sim();
        final snap = s?.snapshot;
        final m = snap?.measurements ?? wallbox.measurements.value;
        return ai.ask(
          q,
          AiFacts(
            tariff: settings.tariff,
            monthToDateKwh: snap?.monthToDateKwh ?? cost.snapshot.totalKwh,
            voltageV: m?.voltage,
            currentA: m?.current,
            powerW: m?.power,
            state: (snap?.state ?? wallbox.chargingStatus).name,
            faults: snap?.faults.toList() ?? const [],
            sessionKwh: snap?.sessionEnergyWh == null ? null : snap!.sessionEnergyWh! / 1000,
            sessionCostEgp: snap?.sessionCostEgp,
            chargerSettingA: snap?.chargerSettingA ?? 16,
            capacityKwh: settings.vehicleCapacityKwh,
            simulated: s != null,
          ),
        );
      },
      contextFor: (now) {
        final s = sim();
        final cfg = s?.config ?? const SimConfig();
        return planContextFor(cfg,
            now: now,
            currentChargerSettingA: s?.snapshot.chargerSettingA ?? cfg.chargerSettingA,
            tariff: settings.tariff,
            billingStartDay: settings.billingStartDay);
      },
    );
  }

  /// Month-end household forecast for the current billing period (ESTIMATE, Run 3).
  /// Input = month-to-date kWh the cost tracker knows (household estimate + EV
  /// energy recorded here); tier from the configured tariff.
  MonthlyForecast? monthlyForecast({DateTime? now}) {
    final s = cost.snapshot;
    final t = now ?? DateTime.now();
    DateTime day(DateTime d) => DateTime.utc(d.year, d.month, d.day); // whole days, DST-safe
    final days = day(s.periodEnd).difference(day(s.periodStart)).inDays;
    final elapsed = day(t).difference(day(s.periodStart)).inDays;
    if (elapsed < 1 || elapsed >= days) return null;
    return MonthlyForecast.fromTotal(s.totalKwh, elapsed,
        periodStart: s.periodStart,
        daysInPeriod: days,
        tariff: s.tariff,
        inputSource: settings.connectionMode == ConnectionMode.simulator ? 'SIM' : 'MANUAL');
  }

  WallboxService createService() {
    switch (settings.connectionMode) {
      case ConnectionMode.simulator:
        // Virtual wallbox: SIM origin only, no path to the physical services.
        return VirtualWallboxService();
      case ConnectionMode.remote:
        return RemoteWallboxService(
          baseUrl: Uri.parse(settings.cloudUrl.isEmpty ? 'https://invalid.local' : settings.cloudUrl),
          token: settings.cloudToken ?? '',
          http: createCloudHttp(),
        );
      case ConnectionMode.esp32:
        final host = settings.esp32Host;
        final port = settings.esp32Port;
        return Esp32WallboxService(
          transportFactory: () => switch (settings.transport) {
            Esp32TransportKind.webSocket => WebSocketTransport(host: host, port: port),
            Esp32TransportKind.httpPolling => HttpPollingTransport(host: host, port: port),
          },
        );
    }
  }

  /// (Re)connect using the current settings.
  Future<void> connect() => wallbox.attach(createService());
}

/// Exposes [AppServices] to the widget tree. The references never change,
/// so dependents are never rebuilt by this widget; they listen to the
/// individual notifiers they need.
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.services, required super.child});

  final AppServices services;

  static AppServices of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.services;

  @override
  bool updateShouldNotify(AppScope oldWidget) => false;
}

extension AppScopeContext on BuildContext {
  AppServices get services => AppScope.of(this);
  WallboxController get wallbox => AppScope.of(this).wallbox;
  AppSettings get settings => AppScope.of(this).settings;
  CostTracker get cost => AppScope.of(this).cost;
  MissionControlState get missionControl => AppScope.of(this).missionControl;
  TwinLabState get twinLab => AppScope.of(this).twinLab;
  PlannerState get planner => AppScope.of(this).planner;
  AssistantController get assistant => AppScope.of(this).assistant;
  AnomalyFeed get anomalyFeed => AppScope.of(this).anomalyFeed;
  SmartChargeAi get ai => AppScope.of(this).ai;
  TwinRunController get twinRun => AppScope.of(this).twinRun;
  LocalMissionStore get localMissions => AppScope.of(this).localMissions;
}
