import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/edge_ai/anomaly_feed.dart';
import 'package:smartcharge/edge_ai/anomaly_status.dart';
import 'package:smartcharge/edge_ai/sim_replay_data.dart';
import 'package:smartcharge/forecast/monthly_forecast.dart';
import 'package:smartcharge/models/tariff.dart';
import 'package:smartcharge/screens/edge_ai/edge_ai_screen.dart';
import 'package:smartcharge/screens/simulator/simulation_banner.dart';
import 'package:smartcharge/services/esp32/esp32_codec.dart';
import 'package:smartcharge/simulator/sim_config.dart';
import 'package:smartcharge/simulator/uci_house_profile.dart';

Map<String, dynamic> _frame({Map<String, dynamic>? anomaly}) => {
      'v': 1, 'type': 'telemetry', 'seq': 7, 'ts': 0,
      'device': {'id': 'WB-001', 'name': 'G', 'fw': '1.0.0-sim', 'source': 'REAL'},
      'power': {'grid': true, 'backup': false},
      'charging': {'state': 'CHARGING', 'contactor': 'CLOSED', 'rfid': 'AUTHENTICATED', 'faults': <String>[]},
      'measurements': {'voltageV': 229.0, 'currentA': 15.9, 'powerW': 3600.0, 'energyWh': 10},
      'anomaly': ?anomaly,
    };

void main() {
  group('anomaly telemetry', () {
    test('REAL block keeps UNCALIBRATED and the model label', () {
      final s = AnomalyStatus.fromJson({
        'model': 'anomaly-v1.0.0', 'label': anomalyModelLabel, 'source': 'REAL',
        'labels': [anomalyModelLabel, 'UNCALIBRATED'], 'score': 1.42, 'class': 'voltage_sag_under_load',
        'flags': ['SAG_RULE'], 'warn': true, 'consecutive': 6, 'frames': 99, 'autoPause': false,
      })!;
      expect(s.isSim, isFalse);
      expect(s.labels, [anomalyModelLabel, 'UNCALIBRATED']);
      expect(s.anomalyClass, AnomalyClass.voltageSagUnderLoad);
      expect(s.flags, ['SAG_RULE']);
      expect(s.warn, isTrue);
    });

    test('SIM block always carries SIMULATED; missing model label is added', () {
      final s = AnomalyStatus.fromJson({'source': 'SIM', 'labels': <String>[], 'class': 'bogus'})!;
      expect(s.labels, [anomalyModelLabel, 'SIMULATED']);
      expect(s.anomalyClass, AnomalyClass.normal);
      expect(AnomalyStatus.fromJson('x'), isNull);
      expect(AnomalyStatus.fromJson(null), isNull);
    });

    test('codec: telemetry with and without the anomaly block (older firmware stays compatible)', () {
      final now = DateTime(2026, 10, 27);
      final a = Esp32Codec.telemetry(_frame(anomaly: {'source': 'SIM', 'class': 'current_fluctuation', 'warn': true, 'score': 2.0}),
          receivedAt: now);
      expect(a.anomaly!.anomalyClass, AnomalyClass.currentFluctuation);
      expect(a.anomaly!.labels, contains('SIMULATED'));
      expect(Esp32Codec.telemetry(_frame(), receivedAt: now).anomaly, isNull);
    });
  });

  group('SIM replay feed', () {
    test('one pass over the stream warns in every anomaly clip, like the firmware SIM test', () {
      final feed = AnomalyFeed(device: ValueNotifier<AnomalyStatus?>(null));
      final warnedClips = <int>{};
      var clip = -1;
      for (var k = 0; k < AnomalyFeed.replayFrames; k++) {
        if (simReplayClipStarts.contains(k)) clip++;
        feed.step();
        if (feed.current!.warn) warnedClips.add(clip);
        expect(feed.current!.labels, contains('SIMULATED'));
      }
      expect(warnedClips, containsAll([1, 2, 3, 4, 5, 6, 7]), reason: 'clip 0 is the normal clip');
      expect(warnedClips.contains(0), isFalse, reason: 'no warning in the normal clip');
      // firmware/test/test_anomaly replays the same stream and counts 10 warnings (Run 4 shipped model v2;
      // 13 with the Run 3 model v1).
      expect(feed.warnings, 10);
      expect(feed.scores.length, feed.historyLength);
      feed.dispose();
    });

    test('device mode follows the controller notifier', () {
      final dev = ValueNotifier<AnomalyStatus?>(null);
      final feed = AnomalyFeed(device: dev)..setMode(AnomalyFeedMode.device);
      dev.value = AnomalyStatus.fromJson({'source': 'REAL', 'score': 0.4, 'class': 'normal'});
      dev.value = AnomalyStatus.fromJson({'source': 'REAL', 'score': 1.3, 'class': 'overcurrent_creep', 'warn': true});
      expect(feed.scores, [0.4, 1.3]);
      expect(feed.current!.anomalyClass, AnomalyClass.overcurrentCreep);
      feed.dispose();
    });
  });

  group('monthly forecast', () {
    test('Dart port reproduces every Python golden vector', () {
      final vecs = jsonDecode(File('test/fixtures/forecast_vectors.json').readAsStringSync()) as List;
      expect(vecs.length, greaterThanOrEqualTo(20));
      for (final v in vecs.cast<Map<String, dynamic>>()) {
        final daily = [for (final x in v['daily'] as List) (x as num).toDouble()];
        final f = MonthlyForecast.predict(daily, periodStart: DateTime(v['year'] as int, v['month'] as int, 1));
        final e = v['expected'] as Map<String, dynamic>;
        for (final (got, key) in [(f.predictedKwh, 'predicted_kwh'), (f.lowKwh, 'low_kwh'), (f.highKwh, 'high_kwh'), (f.mtdKwh, 'mtd_kwh')]) {
          expect(got, closeTo((e[key] as num).toDouble(), 1e-6 * (e[key] as num).abs() + 1e-9), reason: '$v $key');
        }
        expect(f.daysInPeriod, e['days_in_month']);
      }
    });

    test('tier crossing comes from the existing tariff module', () {
      const t = ElectricityTariff.egyptResidential2026;
      final f = MonthlyForecast.fromTotal(150, 15, periodStart: DateTime(2026, 10, 1), tariff: t);
      expect(f.currentBracket, t.bracketIndexFor(150));
      expect(f.predictedBracket, t.bracketIndexFor(f.predictedKwh));
      expect(f.predictedKwh, greaterThan(200));
      expect(f.crossesTier, isTrue);
      expect(f.boundaryKwh, 200);
      expect(f.labels, ['≈ Approx.', 'TRAINED ON PUBLIC DATA (UCI)']); // Run 7 label (was ESTIMATE)
      final low = MonthlyForecast.fromTotal(20, 15, periodStart: DateTime(2026, 10, 1), tariff: t);
      expect(low.crossesTier, isFalse);
    });

    test('billing periods that do not start on the 1st, and bad input', () {
      final f = MonthlyForecast.fromTotal(100, 10, periodStart: DateTime(2026, 10, 15), daysInPeriod: 31);
      expect(f.daysInPeriod, 31);
      expect(f.predictedKwh, greaterThan(100));
      expect(() => MonthlyForecast.predict(const [], periodStart: DateTime(2026, 10, 1)), throwsArgumentError);
    });
  });

  group('screen', () {
    testWidgets('simulation: banner, provenance badges, chart, forecast labels, credits', (tester) async {
      tester.view.physicalSize = const Size(800, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final feed = AnomalyFeed(device: ValueNotifier<AnomalyStatus?>(null));
      for (var k = 0; k < 700; k++) {
        feed.step();
      }
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: EdgeAiScreen(
          feed: feed,
          simulation: true,
          forecast: () => MonthlyForecast.fromTotal(150, 15,
              periodStart: DateTime(2026, 10, 1), tariff: ElectricityTariff.egyptResidential2026, inputSource: 'SIM'),
        ),
      ));
      // setMode(simReplay) in initState keeps the feed; step once more to render a frame.
      feed.step();
      await tester.pump();
      expect(find.text(SimulationModeBanner.text), findsOneWidget);
      expect(find.byKey(const Key('edge-badge-$anomalyModelLabel')), findsOneWidget);
      expect(find.byKey(const Key('edge-badge-SIMULATED')), findsOneWidget);
      expect(find.byKey(const Key('edge-score-chart')), findsOneWidget);
      expect(find.byKey(const Key('edge-class')), findsOneWidget);
      expect(find.byKey(const Key('edge-disclaimer')), findsOneWidget);
      expect(find.byKey(const Key('forecast-badge-≈ Approx.')), findsOneWidget);
      expect(find.byKey(const Key('forecast-badge-TRAINED ON PUBLIC DATA (UCI)')), findsOneWidget);
      expect(find.byKey(const Key('forecast-tier')), findsOneWidget);
      expect(find.textContaining('UCI Individual Household'), findsOneWidget);
      expect(find.textContaining('ACN-Data'), findsWidgets);
      await tester.tap(find.byKey(const Key('edge-replay')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(feed.replaying, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(feed.replaying, isFalse, reason: 'replay stops when the screen closes');
      feed.dispose();
    });

    testWidgets('wallbox mode without anomaly data says so; no SIMULATION banner', (tester) async {
      final feed = AnomalyFeed(device: ValueNotifier<AnomalyStatus?>(null));
      await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: EdgeAiScreen(feed: feed, simulation: false)));
      expect(find.text(SimulationModeBanner.text), findsNothing);
      expect(find.byKey(const Key('edge-no-device-data')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      feed.dispose();
    });
  });

  test('Simulator house profile from UCI public data: 96 quarter-hours, plausible household currents', () {
    expect(uciHouseQuarterHourA.length, 96);
    expect(uciHouseQuarterHourA.every((a) => a > 0 && a < 40), isTrue);
    expect(HouseProfile.uciMedian.label, contains('UCI'));
    expect(HouseProfile.uciMedian.baseCurrentA(DateTime(2026, 10, 27, 20, 10)), uciHouseQuarterHourA[80]);
  });

  test('isolation: edge-AI and forecast code cannot reach a command path', () {
    final files = [
      ...Directory('lib/edge_ai').listSync(),
      ...Directory('lib/forecast').listSync(),
      ...Directory('lib/screens/edge_ai').listSync(),
    ].whereType<File>();
    const forbidden = ['services/esp32', 'services/cloud', 'wallbox_controller.dart', 'wallbox_command.dart', 'virtual_wallbox', 'app_scope.dart'];
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final bad in forbidden) {
        expect(src.contains(bad), isFalse, reason: '${f.path} must not import $bad');
      }
      expect(RegExp(r'\.(execute|startCharging|stopCharging|pause|resume)\(').hasMatch(src), isFalse, reason: f.path);
    }
  });
}
