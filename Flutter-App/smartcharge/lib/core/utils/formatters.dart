/// Presentation formatting for electrical quantities, durations and dates.
/// Kept dependency-free (no intl) so it works offline on the wallbox AP.
abstract final class Fmt {
  static const placeholder = '—';

  static String fixed(double? v, int digits) => v == null || v.isNaN ? placeholder : v.toStringAsFixed(digits);

  /// Power given in watts, rendered in kW with an automatic W fallback.
  static ({String value, String unit}) power(double? watts) {
    if (watts == null) return (value: placeholder, unit: 'kW');
    if (watts.abs() < 1000) return (value: watts.toStringAsFixed(0), unit: 'W');
    return (value: (watts / 1000).toStringAsFixed(2), unit: 'kW');
  }

  /// Energy given in Wh, rendered in kWh with a Wh fallback.
  static ({String value, String unit}) energy(double? wh) {
    if (wh == null) return (value: placeholder, unit: 'kWh');
    if (wh.abs() < 100) return (value: wh.toStringAsFixed(0), unit: 'Wh');
    return (value: (wh / 1000).toStringAsFixed(2), unit: 'kWh');
  }

  static String kwh(double wh, {int digits = 1}) => '${(wh / 1000).toStringAsFixed(digits)} kWh';
  static String kw(double w, {int digits = 2}) => '${(w / 1000).toStringAsFixed(digits)} kW';

  /// 01h 42m / 12m 04s
  static String duration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int n) => n.toString().padLeft(2, '0');
    if (h > 0) return '${two(h)}h ${two(m)}m';
    return '${two(m)}m ${two(s)}s';
  }

  /// 01:42:07
  static String clock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}';
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  static String time(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static String timeSeconds(DateTime t) => '${time(t)}:${t.second.toString().padLeft(2, '0')}';

  static String date(DateTime t) => '${_weekdays[t.weekday - 1]}, ${t.day} ${_months[t.month - 1]}';

  static String dateTime(DateTime t) => '${date(t)} · ${time(t)}';

  /// "Today", "Yesterday", weekday for the current week, else a date.
  static String relativeDay(DateTime t, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    if (diff < 7) {
      const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      return names[t.weekday - 1];
    }
    return '${t.day} ${_months[t.month - 1]} ${t.year}';
  }

  static String ago(DateTime t, {DateTime? now}) {
    final d = (now ?? DateTime.now()).difference(t);
    if (d.inSeconds < 10) return 'just now';
    if (d.inMinutes < 1) return '${d.inSeconds}s ago';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return date(t);
  }
}
