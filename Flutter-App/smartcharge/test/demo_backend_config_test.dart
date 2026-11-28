// Defense demo: the app may use a plain-HTTP backend ONLY on the local network,
// and the one-tap SIMULATION fallback is clearly labelled.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/screens/dashboard/dashboard_screen.dart';
import 'package:smartcharge/services/cloud/cloud.dart';

void main() {
  test('backend URL rule: https anywhere, http only to localhost or private LAN IPv4', () {
    bool ok(String u) => isAllowedCloudUri(Uri.tryParse(u));
    expect(ok('https://br-ancient.example.neon.tech'), isTrue);
    expect(ok('http://10.199.95.247:8787'), isTrue);
    expect(ok('http://192.168.1.20:8787'), isTrue);
    expect(ok('http://172.16.0.5:8787'), isTrue);
    expect(ok('http://127.0.0.1:8787'), isTrue);
    expect(ok('http://localhost:8787'), isTrue);
    expect(ok('http://172.32.0.1:8787'), isFalse);
    expect(ok('http://8.8.8.8:8787'), isFalse);
    expect(ok('http://example.com'), isFalse);
    expect(ok('http://192.168.1.300'), isFalse);
    expect(ok('ftp://192.168.1.2'), isFalse);
    expect(ok(''), isFalse);
  });

  testWidgets('one-tap fallback card says SIMULATION', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: AppTheme.dark(), home: const Scaffold(body: SimulationFallbackCard())));
    expect(find.textContaining('SIMULATION'), findsOneWidget);
    expect(find.text('Wallbox not responding?'), findsOneWidget);
  });
}
