// AI charging assistant — structured intents (Run 2).
//
// The backend (cloud/lib/assistant.js) asks Gemini for ONE JSON intent and
// validates it. The app parses that response again, just as strictly: unknown
// fields, unknown intents and simulator events outside the whitelist are
// rejected. An intent is data; it never calls a function by itself — the
// AssistantController maps each kind to a fixed deterministic function.
//
// Pure Dart: no Flutter, no services.

/// The only intents the assistant understands.
enum AssistantIntentKind {
  setGoal('set_goal'),
  checkFeasibility('check_feasibility'),
  comparePlans('compare_plans'),
  estimateCost('estimate_cost'),
  simulateEvent('simulate_event'),
  explain('explain'),
  clarify('clarify');

  const AssistantIntentKind(this.wire);
  final String wire;

  static AssistantIntentKind? fromWire(Object? s) {
    for (final k in values) {
      if (k.wire == s) return k;
    }
    return null;
  }

  /// Intents that need a computed plan.
  bool get plans => this == setGoal || this == checkFeasibility || this == comparePlans || this == estimateCost;
}

/// Simulator events the assistant may PROPOSE (whitelist). Running one still
/// needs the user's button press.
enum SimEventRequest {
  telemetryLoss('telemetry_loss', 'Telemetry loss', 'انقطاع البيانات'),
  staleData('stale_data', 'Stale data', 'بيانات قديمة'),
  housePeakLoad('house_peak_load', 'House peak load', 'ذروة حمل المنزل'),
  lowVoltage('low_voltage', 'Low evening voltage', 'انخفاض الجهد مساءً'),
  noisySensors('noisy_sensors', 'Noisy sensors', 'حساسات بها تشويش');

  const SimEventRequest(this.wire, this.labelEn, this.labelAr);
  final String wire;
  final String labelEn;
  final String labelAr;
  String label(String lang) => lang == 'ar' ? labelAr : labelEn;

  static SimEventRequest? fromWire(Object? s) {
    for (final e in values) {
      if (e.wire == s) return e;
    }
    return null;
  }
}

/// Inputs a goal can need (also the `missing` / `pendingFields` vocabulary).
enum GoalField {
  currentSocPct('currentSocPct'),
  targetSocPct('targetSocPct'),
  batteryCapacityKwh('batteryCapacityKwh'),
  targetKwh('targetKwh'),
  deadline('deadline'),
  chargerSettingA('chargerSettingA'),
  compareStart('compareStart');

  const GoalField(this.wire);
  final String wire;

  /// Fields the backend schema knows (compareStart is app-side only).
  bool get onWire => this != compareStart;

  static GoalField? fromWire(Object? s) {
    for (final f in values) {
      if (f.wire == s) return f;
    }
    return null;
  }
}

enum ExplainTopic {
  plan('plan'),
  cost('cost'),
  event('event'),
  infeasibility('infeasibility'),
  assumptions('assumptions');

  const ExplainTopic(this.wire);
  final String wire;
  static ExplainTopic? fromWire(Object? s) {
    for (final t in values) {
      if (t.wire == s) return t;
    }
    return null;
  }
}

/// Values the user stated, as extracted and grounded by the backend.
class IntentSlots {
  const IntentSlots({
    this.currentSocPct,
    this.targetSocPct,
    this.batteryCapacityKwh,
    this.targetKwh,
    this.chargerSettingA,
    this.deadlineTime,
    this.deadlineDay = 'unspecified',
    this.deadlineAmPmAmbiguous = false,
    this.noDeadline = false,
    this.compareStartTime,
  });

  final double? currentSocPct;
  final double? targetSocPct;
  final double? batteryCapacityKwh;
  final double? targetKwh;
  final double? chargerSettingA;

  /// 24-hour HH:MM, local.
  final String? deadlineTime;

  /// today | tomorrow | unspecified
  final String deadlineDay;
  final bool deadlineAmPmAmbiguous;
  final bool noDeadline;
  final String? compareStartTime;

  bool get isEmpty =>
      currentSocPct == null &&
      targetSocPct == null &&
      batteryCapacityKwh == null &&
      targetKwh == null &&
      chargerSettingA == null &&
      deadlineTime == null &&
      !noDeadline &&
      compareStartTime == null;
}

/// One validated intent.
class AssistantIntent {
  const AssistantIntent({
    required this.kind,
    required this.language,
    this.slots = const IntentSlots(),
    this.event,
    this.explainTopic,
    this.missing = const [],
  });

  final AssistantIntentKind kind;

  /// 'en' | 'ar'
  final String language;
  final IntentSlots slots;
  final SimEventRequest? event;
  final ExplainTopic? explainTopic;
  final List<GoalField> missing;
}

/// A rejected value (range) or an ungrounded one (not in the user's text).
class SlotIssue {
  const SlotIssue(this.field, this.value, [this.reason]);
  final String field;
  final Object? value;
  final String? reason;
}

/// The backend's `POST /api/app/assistant` success body, parsed strictly.
class IntentResponse {
  const IntentResponse(this.intent, {this.invalid = const [], this.unverified = const []});
  final AssistantIntent intent;
  final List<SlotIssue> invalid;
  final List<SlotIssue> unverified;
}

/// Thrown when a response does not match the contract. [code] is shown as a
/// reason (MODEL_INVALID_OUTPUT / EVENT_NOT_ALLOWED).
class IntentFormatException implements Exception {
  const IntentFormatException(this.code, this.detail);
  final String code;
  final String detail;
  @override
  String toString() => 'IntentFormatException($code: $detail)';
}

const _hhmm = r'^([01][0-9]|2[0-3]):[0-5][0-9]$';
final _hhmmRe = RegExp(_hhmm);

const _slotKeys = {
  'currentSocPct', 'targetSocPct', 'batteryCapacityKwh', 'targetKwh', 'chargerSettingA',
  'deadlineTime', 'deadlineDay', 'deadlineAmPmAmbiguous', 'noDeadline', 'compareStartTime',
};
const _intentKeys = {'intent', 'language', 'slots', 'event', 'explainTopic', 'missing'};
const _responseKeys = {'ok', 'simulationOnly', 'intent', 'invalid', 'unverified', 'ai'};

Never _bad(String detail, [String code = 'MODEL_INVALID_OUTPUT']) => throw IntentFormatException(code, detail);

Map<String, Object?> _obj(Object? o, String path, Set<String> allowed) {
  if (o is! Map) _bad('$path: expected object');
  for (final k in o.keys) {
    if (k is! String || !allowed.contains(k)) _bad('$path.$k: unknown field');
  }
  return o.cast<String, Object?>();
}

double? _num(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v == null) return null;
  if (v is! num || !v.isFinite) _bad('$k: expected number');
  return v.toDouble();
}

String? _time(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v == null) return null;
  if (v is! String || !_hhmmRe.hasMatch(v)) _bad('$k: expected HH:MM');
  return v;
}

bool _bool(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v == null) return false;
  if (v is! bool) _bad('$k: expected boolean');
  return v;
}

/// Parse one intent object (the `intent` member of the backend response).
AssistantIntent parseIntent(Object? json) {
  final m = _obj(json, 'intent', _intentKeys);
  final kind = AssistantIntentKind.fromWire(m['intent']) ?? _bad('intent: unknown "${m['intent']}"');
  final lang = m['language'];
  if (lang != 'en' && lang != 'ar') _bad('language: expected en|ar');
  SimEventRequest? event;
  if (m['event'] != null) {
    event = SimEventRequest.fromWire(m['event']) ?? _bad('event: "${m['event']}" is not allowed', 'EVENT_NOT_ALLOWED');
  }
  if (kind == AssistantIntentKind.simulateEvent && event == null) _bad('event: required for simulate_event');
  ExplainTopic? topic;
  if (m['explainTopic'] != null) topic = ExplainTopic.fromWire(m['explainTopic']) ?? _bad('explainTopic: unknown');
  final missing = <GoalField>[];
  final rawMissing = m['missing'];
  if (rawMissing != null) {
    if (rawMissing is! List) _bad('missing: expected array');
    for (final x in rawMissing) {
      final f = GoalField.fromWire(x);
      if (f == null || !f.onWire) _bad('missing: unknown field "$x"');
      if (!missing.contains(f)) missing.add(f);
    }
  }
  final s = _obj(m['slots'] ?? const <String, Object?>{}, 'slots', _slotKeys);
  final day = s['deadlineDay'] ?? 'unspecified';
  if (day != 'today' && day != 'tomorrow' && day != 'unspecified') _bad('deadlineDay: expected today|tomorrow|unspecified');
  return AssistantIntent(
    kind: kind,
    language: lang as String,
    event: event,
    explainTopic: topic,
    missing: missing,
    slots: IntentSlots(
      currentSocPct: _num(s, 'currentSocPct'),
      targetSocPct: _num(s, 'targetSocPct'),
      batteryCapacityKwh: _num(s, 'batteryCapacityKwh'),
      targetKwh: _num(s, 'targetKwh'),
      chargerSettingA: _num(s, 'chargerSettingA'),
      deadlineTime: _time(s, 'deadlineTime'),
      deadlineDay: day as String,
      deadlineAmPmAmbiguous: _bool(s, 'deadlineAmPmAmbiguous'),
      noDeadline: _bool(s, 'noDeadline'),
      compareStartTime: _time(s, 'compareStartTime'),
    ),
  );
}

List<SlotIssue> _issues(Object? o, String path) {
  if (o == null) return const [];
  if (o is! List) _bad('$path: expected array');
  return [
    for (final x in o)
      if (x is Map && x['field'] is String)
        SlotIssue(x['field'] as String, x['value'], x['reason'] is String ? x['reason'] as String : null)
      else
        _bad('$path: bad item'),
  ];
}

/// Parse the whole success body of `POST /api/app/assistant`.
IntentResponse parseIntentResponse(Object? json) {
  final m = _obj(json, r'$', _responseKeys);
  if (m['ok'] != true) _bad('ok: expected true');
  return IntentResponse(
    parseIntent(m['intent']),
    invalid: _issues(m['invalid'], 'invalid'),
    unverified: _issues(m['unverified'], 'unverified'),
  );
}
