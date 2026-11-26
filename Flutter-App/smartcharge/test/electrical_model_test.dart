import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:smartcharge/services/mock/electrical_model.dart';

void main() {
  group('ElectricalModel physics', () {
    late ElectricalModel model;
    late DateTime t;
    const dt = Duration(milliseconds: 500);

    setUp(() {
      model = ElectricalModel(random: math.Random(42));
      t = DateTime(2026, 1, 1);
    });

    test('P = Vrms · Irms · PF on every sample', () {
      for (var i = 0; i < 200; i++) {
        t = t.add(dt);
        final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 16);
        if (m.powerFactor == null) continue;
        expect(m.power!, closeTo(m.voltage! * m.current! * m.powerFactor!, 1e-6));
      }
    });

    test('energy is the time integral of power', () {
      var expected = 0.0;
      for (var i = 0; i < 7200; i++) {
        t = t.add(dt);
        final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 16);
        expected += m.power! * 0.5 / 3600;
      }
      expect(model.energyWh, closeTo(expected, 1e-6));
      // 1 h at ~16 A, ~230 V, PF ~0.99 ≈ 3.6 kWh.
      expect(model.energyWh, inInclusiveRange(3400, 3800));
    });

    test('values stay within realistic bounds and change smoothly', () {
      double? lastV;
      for (var i = 0; i < 2000; i++) {
        t = t.add(dt);
        final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 16);
        expect(m.voltage!, inInclusiveRange(215, 242));
        expect(m.frequency!, inInclusiveRange(49.8, 50.2));
        if (m.powerFactor != null) expect(m.powerFactor!, inInclusiveRange(0.5, 1.0));
        if (lastV != null) expect((m.voltage! - lastV).abs(), lessThan(3));
        lastV = m.voltage;
      }
    });

    test('terminal voltage sags under load: V = Vsource − I·R', () {
      for (var i = 0; i < 100; i++) {
        t = t.add(dt);
        final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 20);
        expect(m.voltage!, closeTo(model.sourceVoltage - m.current! * model.supplyResistance, 1e-9));
      }
      expect(model.sourceVoltage - model.step(dt: dt, now: t.add(dt), contactorClosed: true, demandA: 20).voltage!,
          greaterThan(1.5));
    });

    test('no current flows with the contactor open; PF undefined', () {
      t = t.add(dt);
      final m = model.step(dt: dt, now: t, contactorClosed: false, demandA: 16);
      expect(m.current, 0);
      expect(m.power, 0);
      expect(m.powerFactor, isNull);
    });

    test('grid loss: no voltage waveform, no current, no frequency', () {
      model.gridAvailable = false;
      t = t.add(dt);
      final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 16);
      expect(m.voltage, 0);
      expect(m.current, 0);
      expect(m.power, 0);
      expect(m.frequency, isNull);
    });

    test('voltage sensor fault removes voltage-derived quantities', () {
      model.voltageSensorOk = false;
      t = t.add(dt);
      final m = model.step(dt: dt, now: t, contactorClosed: true, demandA: 16);
      expect(m.voltage, isNull);
      expect(m.power, isNull);
      expect(m.frequency, isNull);
      expect(m.current, isNotNull);
    });
  });
}
