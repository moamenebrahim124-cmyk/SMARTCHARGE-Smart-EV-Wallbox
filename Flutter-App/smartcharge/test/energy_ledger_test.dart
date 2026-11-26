import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartcharge/state/energy_ledger.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('billing period honours the start day', () {
    final a = billingPeriod(DateTime(2026, 10, 12), 1);
    expect(a.start, DateTime(2026, 10, 1));
    expect(a.end, DateTime(2026, 11, 1));
    final b = billingPeriod(DateTime(2026, 10, 3), 15);
    expect(b.start, DateTime(2026, 9, 15));
    expect(b.end, DateTime(2026, 10, 15));
    final c = billingPeriod(DateTime(2027, 1, 5), 10);
    expect(c.start, DateTime(2026, 12, 10));
  });

  test('live session deltas are counted once, never twice', () async {
    final prefs = await SharedPreferences.getInstance();
    final l = EnergyLedger(prefs, 'esp32')..ensurePeriod(DateTime(2026, 10, 1));
    expect(l.recordSession('S-1', 500), 500);
    expect(l.recordSession('S-1', 1500), 1000);
    expect(l.recordSession('S-1', 1500), 0); // repeated telemetry frame
    expect(l.recordSession('S-1', 1200), 0); // never goes backwards
    expect(l.evWh, 1500);
  });

  test('reconcile adds sessions finished while the app was closed, only in this period', () async {
    final prefs = await SharedPreferences.getInstance();
    final start = DateTime(2026, 10, 1);
    final l = EnergyLedger(prefs, 'esp32')..ensurePeriod(start);
    l.recordSession('S-1', 2000); // seen live
    final added = l.reconcile([
      (id: 'S-1', energyWh: 2000, end: DateTime(2026, 10, 5)), // already counted
      (id: 'S-2', energyWh: 3000, end: DateTime(2026, 10, 6)), // missed while offline
      (id: 'S-0', energyWh: 9000, end: DateTime(2026, 9, 28)), // previous month
      (id: 'S-3', energyWh: 700, end: null), // still active: handled live
    ], start);
    expect(added, 3000);
    expect(l.evWh, 5000);
  });

  test('state persists across restarts; a new period resets the month but keeps the high-water marks', () async {
    final prefs = await SharedPreferences.getInstance();
    final a = EnergyLedger(prefs, 'esp32')..ensurePeriod(DateTime(2026, 10, 1));
    a.recordSession('S-9', 4000);
    a.markNotified('approach:2');
    a.setLastBracket(1);
    a.save(force: true);

    final b = EnergyLedger(prefs, 'esp32')..load();
    expect(b.ensurePeriod(DateTime(2026, 10, 1)), isFalse);
    expect(b.evWh, 4000);
    expect(b.wasNotified('approach:2'), isTrue);
    expect(b.lastBracket, 1);

    expect(b.ensurePeriod(DateTime(2026, 11, 1)), isTrue);
    expect(b.evWh, 0);
    expect(b.lastBracket, -1);
    expect(b.wasNotified('approach:2'), isFalse);
    // The same session continuing into November only adds new energy.
    expect(b.recordSession('S-9', 4500), 500);
  });

  test('simulator and ESP32 ledgers are separate', () async {
    final prefs = await SharedPreferences.getInstance();
    final sim = EnergyLedger(prefs, 'simulator')..ensurePeriod(DateTime(2026, 10, 1));
    sim.recordSession('S-1', 9999);
    sim.save(force: true);
    final esp = EnergyLedger(prefs, 'esp32')..load();
    expect(esp.evWh, 0);
  });
}
