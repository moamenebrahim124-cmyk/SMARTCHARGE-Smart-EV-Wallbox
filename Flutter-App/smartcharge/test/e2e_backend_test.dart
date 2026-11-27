// End-to-end test of the Flutter app's REAL network path against the local backend:
//   simulated wallbox -> backend -> app (RemoteWallboxService, MissionControlState) -> AI.
//
// Skipped unless a local backend is running:
//   cd cloud && node scripts/e2e_demo.mjs --keep            (prints READY; pair code 13572468)
//   cd smartcharge && flutter test test/e2e_backend_test.dart --dart-define=E2E_BACKEND=http://127.0.0.1:8787
// The app accepts plain http:// only for localhost.
@Tags(['e2e'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/services/cloud/cloud.dart';
import 'package:smartcharge/state/app_settings.dart';
import 'package:smartcharge/state/mission_control.dart';

const backend = String.fromEnvironment('E2E_BACKEND');
const pairCode = String.fromEnvironment('E2E_PAIR', defaultValue: '13572468');

void main() {
  test('app <-> local backend <-> simulated wallbox <-> AI', () async {
    if (backend.isEmpty) {
      markTestSkipped('set --dart-define=E2E_BACKEND=http://127.0.0.1:8787 (see file header)');
      return;
    }
    final http = createCloudHttp();
    final base = Uri.parse(backend);

    // 1. Pair exactly as the app's Settings -> Connection does.
    final (code, pair) = await http.request('POST', base.replace(path: '/api/app/pair'), body: {'code': pairCode});
    expect(code, 200, reason: 'pairing failed: $pair');
    final token = pair!['token'] as String;

    // 2. Live telemetry through the remote service + the real codec.
    final svc = RemoteWallboxService(baseUrl: base, token: token, http: http, pollEvery: const Duration(seconds: 1));
    final first = svc.telemetry.first;
    await svc.connect();
    final t = await first.timeout(const Duration(seconds: 10));
    expect(t.status.deviceId, 'WB-001');
    expect(t.status.firmwareVersion, '1.7.0');
    expect(t.status.measurementSource, 'SIMULATED', reason: 'the simulator must stay labelled SIMULATED in the app');
    expect(t.chargingStatus, ChargingStatus.charging);
    expect(t.measurements.current, closeTo(9.12, 1e-6));
    expect(t.status.relayOutputOn, isTrue);
    expect(t.status.gridMeasured, isTrue);
    await svc.disconnect();

    // 3. Mission Control + AI (scripted offline model on the local server).
    SharedPreferences.setMockInitialValues({'cloudToken': token, 'cloudUrl': backend});
    final settings = await AppSettings.load();
    final mc = MissionControlState(settings: settings, http: http);
    await mc.refresh();
    expect(mc.error, isNull);
    expect(mc.aiAvailable, isTrue);

    await mc.ask('How is the charging going?');
    final a = mc.chat.last;
    expect(a.role, ChatRole.assistant, reason: a.text);
    expect(a.text, contains('9.12 A'));
    expect(a.evidence.any((e) => e.source == 'WALLBOX_TELEMETRY' && e.provenance == 'SIMULATED'), isTrue);

    await mc.ask('please resume charging');
    expect(mc.chat.last.toolCalls.any((c) => c.name == 'request_contactor_state_change' && !c.ok), isTrue,
        reason: 'the AI must not be able to resume');

    await mc.ask('stop charging now');
    await mc.refresh();
    expect(mc.pendingProposals.map((p) => p.action), contains('STOP'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
