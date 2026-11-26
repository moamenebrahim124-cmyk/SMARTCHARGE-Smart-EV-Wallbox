import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Billing cycle that contains [now], starting on [startDay] (1–28).
({DateTime start, DateTime end}) billingPeriod(DateTime now, int startDay) {
  final day = startDay.clamp(1, 28);
  final thisMonth = DateTime(now.year, now.month, day);
  final start = now.isBefore(thisMonth) ? DateTime(now.year, now.month - 1, day) : thisMonth;
  return (start: start, end: DateTime(start.year, start.month + 1, day));
}

/// Month-to-date EV energy, persisted on the phone.
///
/// The wallbox keeps sessions only in RAM, so the app records energy itself:
/// live session deltas while connected, plus completed sessions found in the
/// wallbox history (charged while the app was closed). Each session is counted
/// once (per-session high-water mark). One ledger per [scope] (e.g. connection
/// mode) so simulator energy never ends up in the real bill.
class EnergyLedger {
  EnergyLedger(this._prefs, this.scope);

  final SharedPreferences _prefs;
  final String scope;

  String _period = '';
  double _evWh = 0;
  Map<String, double> _counted = {};
  int _lastBracket = -1;
  Set<String> _notified = {};
  DateTime? _lastSave;
  bool _dirty = false;

  String get _key => 'ledger.$scope';
  double get evWh => _evWh;
  int get lastBracket => _lastBracket;
  bool wasNotified(String key) => _notified.contains(key);

  void load() {
    final raw = _prefs.getString(_key);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      _period = j['period'] as String? ?? '';
      _evWh = (j['evWh'] as num?)?.toDouble() ?? 0;
      _counted = {for (final e in (j['counted'] as Map? ?? {}).entries) e.key as String: (e.value as num).toDouble()};
      _lastBracket = j['lastBracket'] as int? ?? -1;
      _notified = {...(j['notified'] as List? ?? const []).cast<String>()};
    } catch (_) {
      // Corrupt entry: start fresh rather than crash.
    }
  }

  static String periodKey(DateTime start) =>
      '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';

  /// Starts a new month when the billing period changed. Returns true on rollover.
  bool ensurePeriod(DateTime periodStart) {
    final k = periodKey(periodStart);
    if (k == _period) return false;
    _period = k;
    _evWh = 0;
    _lastBracket = -1;
    _notified = {};
    _dirty = true;
    save(force: true);
    return true;
  }

  /// Live update of a session's cumulative energy. Returns the Wh added.
  double recordSession(String sessionId, double energyWh, {DateTime? now}) {
    final prev = _counted[sessionId] ?? 0;
    if (energyWh <= prev) return 0;
    final delta = energyWh - prev;
    _counted[sessionId] = energyWh;
    _evWh += delta;
    _dirty = true;
    _prune();
    save(now: now);
    return delta;
  }

  /// Seen sessions are counted once; unseen ones (finished while the app was
  /// closed) are added if they ended in the current period.
  double reconcile(Iterable<({String id, double energyWh, DateTime? end})> sessions, DateTime periodStart) {
    var added = 0.0;
    for (final s in sessions) {
      final end = s.end;
      if (end == null || end.isBefore(periodStart)) continue;
      added += recordSession(s.id, s.energyWh);
    }
    if (added > 0) save(force: true);
    return added;
  }

  void setLastBracket(int i) {
    if (i == _lastBracket) return;
    _lastBracket = i;
    _dirty = true;
    save(force: true);
  }

  void markNotified(String key) {
    if (_notified.add(key)) {
      _dirty = true;
      save(force: true);
    }
  }

  /// Persists at most every 10 s unless [force]d.
  void save({bool force = false, DateTime? now}) {
    if (!_dirty) return;
    final t = now ?? DateTime.now();
    if (!force && _lastSave != null && t.difference(_lastSave!) < const Duration(seconds: 10)) return;
    _lastSave = t;
    _dirty = false;
    _prefs.setString(
      _key,
      jsonEncode({
        'period': _period,
        'evWh': _evWh,
        'counted': _counted,
        'lastBracket': _lastBracket,
        'notified': _notified.toList(),
      }),
    );
  }

  void _prune() {
    if (_counted.length <= 60) return;
    final keep = _counted.entries.toList().sublist(_counted.length - 40);
    _counted = {for (final e in keep) e.key: e.value};
  }
}
