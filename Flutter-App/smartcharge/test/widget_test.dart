import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/core/theme/app_theme.dart';
import 'package:smartcharge/models/models.dart';
import 'package:smartcharge/widgets/measurement_card/measurement_tile.dart';
import 'package:smartcharge/widgets/power_source/power_sources_strip.dart';

Widget _host(Widget child) => MaterialApp(theme: AppTheme.dark(), home: Scaffold(body: Center(child: SizedBox(width: 360, child: child))));

void main() {
  testWidgets('measurement tile shows a dash (not zero) when unavailable', (tester) async {
    await tester.pumpWidget(_host(const MeasurementTile(
      label: 'Voltage',
      qualifier: 'RMS',
      value: null,
      unit: 'V',
      digits: 1,
      scaleMin: 190,
      scaleMax: 270,
    )));
    expect(find.text('—'), findsOneWidget);
    expect(find.text('0.0'), findsNothing);
  });

  testWidgets('grid loss is stated in words, not only by color', (tester) async {
    const status = WallboxStatus(
      deviceId: 'WB-001',
      name: 'Test',
      online: true,
      gridAvailable: false,
      charging: false,
      contactorState: ContactorState.open,
      rfidState: RfidState.ready,
      backupActive: true,
      voltageSensorStatus: SensorStatus.ok,
      currentSensorStatus: SensorStatus.ok,
      firmwareVersion: '1',
    );
    await tester.pumpWidget(_host(const PowerSourcesStrip(status: status, live: true, charging: false)));
    await tester.pumpAndSettle();
    expect(find.text('OFFLINE'), findsOneWidget); // grid
    expect(find.text('ACTIVE'), findsOneWidget); // electronics backup
    expect(find.text('STOPPED'), findsOneWidget); // EV charging
  });
}
