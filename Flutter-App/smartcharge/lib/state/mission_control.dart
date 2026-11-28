import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ai/smartcharge_ai.dart';
import '../services/cloud/cloud_http.dart';
import 'app_settings.dart';
import 'cost_tracker.dart';

// ───────────────────────── Models (backend JSON → typed) ─────────────────────────

Map<String, dynamic> _m(Object? o) => o is Map ? o.cast<String, dynamic>() : const {};
List<Map<String, dynamic>> _l(Object? o) => o is List ? o.map(_m).toList() : const [];
double? _d(Object? o) => o is num ? o.toDouble() : null;
DateTime? _t(Object? o) => o is num ? DateTime.fromMillisecondsSinceEpoch(o.toInt()) : null;

/// Backend view of the wallbox telemetry (freshness + provenance).
@immutable
class McTelemetry {
  const McTelemetry({required this.freshness, required this.provenance, this.ageMs, this.state});
  factory McTelemetry.fromJson(Map<String, dynamic> j) => McTelemetry(
        freshness: (j['freshness'] as String?) ?? 'UNKNOWN',
        provenance: (j['measurementProvenance'] as String?) ?? 'UNKNOWN',
        ageMs: (j['ageMs'] as num?)?.toInt(),
        state: j['state'] as String?,
      );
  final String freshness;
  final String provenance;
  final int? ageMs;
  final String? state;
}

@immutable
class McStrategyResult {
  const McStrategyResult(this.j);
  final Map<String, dynamic> j;
  String get strategy => j['strategy'] as String? ?? '—';
  bool get feasible => j['feasible'] == true;
  String? get reason => j['reason'] as String?;
  DateTime? get completion => _t(j['completionMs']);
  DateTime? get start => _t(j['startMs']);
  double? get cost => _d(j['estimatedCost']);
  String? get currency => j['currency'] as String?;
  double? get chargingMinutes => _d(j['chargingMinutes']);
  bool get worstCaseFeasible => _m(j['completionBand'])['worstCaseFeasible'] == true;
  List<String> get violations => (j['violations'] as List?)?.cast<String>() ?? const [];
  List<String> get warnings => (j['warnings'] as List?)?.cast<String>() ?? const [];
  List<String> get assumptions => (j['assumptions'] as List?)?.cast<String>() ?? const [];
}

@immutable
class McPlan {
  const McPlan({required this.results, this.recommended, this.notes = const []});
  factory McPlan.fromJson(Map<String, dynamic> j) => McPlan(
        results: _l(j['results']).map(McStrategyResult.new).toList(),
        recommended: j['recommended'] as String?,
        notes: (j['notes'] as List?)?.cast<String>() ?? const [],
      );
  final List<McStrategyResult> results;
  final String? recommended;
  final List<String> notes;
}

@immutable
class McMission {
  const McMission(this.j);
  final Map<String, dynamic> j;
  String get id => j['id'] as String;
  String get status => j['status'] as String? ?? 'UNKNOWN';
  String? get statusReason => j['statusReason'] as String?;
  String get goal => _m(j['spec'])['goal'] as String? ?? '—';
  String? get note => _m(j['spec'])['note'] as String?;
  double? get targetWh => _d(_m(j['resolved'])['targetWh']);
  String? get targetBasis => _m(j['resolved'])['targetBasis'] as String?;
  DateTime? get deadline => _t(_m(j['resolved'])['deadlineMs']);
  String? get powerBasis => _m(j['resolved'])['powerBasis'] as String?;
  double? get powerW => _d(_m(j['resolved'])['powerW']);
  List<String> get assumptions => (_m(j['resolved'])['assumptions'] as List?)?.cast<String>() ?? const [];
  double? get deliveredWh => _d(_m(j['progress'])['deliveredWh']);
  bool get atRisk => _m(j['progress'])['atRisk'] == true;
  String? get dataProvenance => _m(j['progress'])['dataProvenance'] as String?;
  List<String> get missing => (_m(j['progress'])['missing'] as List?)?.cast<String>() ?? const [];
  McPlan? get plan => j['plan'] is Map ? McPlan.fromJson(_m(j['plan'])) : null;
  String get createdBy => j['createdBy'] as String? ?? '—';
  bool get isOpen => !const {'COMPLETED', 'FAILED', 'CANCELLED'}.contains(status);
}

@immutable
class McProposal {
  const McProposal(this.j);
  final Map<String, dynamic> j;
  String get id => j['id'] as String;
  String get action => j['action'] as String? ?? '—';
  String? get reason => j['reason'] as String?;
  String get status => j['status'] as String? ?? '—';
  DateTime? get expiresAt => _t(j['expiresAt']);
  Map<String, dynamic> get result => _m(j['result']);
  Map<String, dynamic> get command => _m(j['command']);
}

@immutable
class McToolCall {
  const McToolCall({required this.name, required this.kind, required this.ok});
  factory McToolCall.fromJson(Map<String, dynamic> j) =>
      McToolCall(name: j['name'] as String? ?? '?', kind: j['kind'] as String? ?? 'UNKNOWN', ok: j['ok'] == true);
  final String name;
  final String kind;
  final bool ok;
}

@immutable
class McFinding {
  const McFinding(this.j);
  final Map<String, dynamic> j;
  String get classification => j['classification'] as String? ?? '—';
  String get code => j['code'] as String? ?? '—';
  String get summary => j['summary'] as String? ?? '';
  String get confidence => j['confidence'] as String? ?? '—';
  List<String> get evidence => (j['evidence'] as List?)?.cast<String>() ?? const [];
  List<String> get nextSteps => (j['nextSteps'] as List?)?.cast<String>() ?? const [];
}

@immutable
class McDiagnosis {
  const McDiagnosis({required this.findings, required this.disclaimer, required this.basis});
  factory McDiagnosis.fromJson(Map<String, dynamic> j) => McDiagnosis(
        findings: _l(j['findings']).map(McFinding.new).toList(),
        disclaimer: j['disclaimer'] as String? ?? '',
        basis: j['basis'] as String? ?? '',
      );
  final List<McFinding> findings;
  final String disclaimer;
  final String basis;
}

@immutable
class McAuditEntry {
  const McAuditEntry(this.j);
  final Map<String, dynamic> j;
  DateTime? get at => _t(j['at']);
  String get actor => j['actor'] as String? ?? '—';
  String get action => j['action'] as String? ?? '—';
  String get outcome => j['outcome'] as String? ?? '—';
}

enum ChatRole { user, assistant, error }

/// Where the data behind an AI reply came from, derived by the BACKEND from the
/// tools that actually ran (never parsed from the model's text):
/// REAL | UNVERIFIED | SIMULATED | USER_ENTERED | ESTIMATE | UNKNOWN.
@immutable
class McEvidence {
  const McEvidence({required this.source, required this.label, required this.provenance});
  factory McEvidence.fromJson(Map<String, dynamic> j) => McEvidence(
        source: j['source'] as String? ?? '—',
        label: j['label'] as String? ?? '—',
        provenance: j['provenance'] as String? ?? 'UNKNOWN',
      );
  final String source;
  final String label;
  final String provenance;
}

@immutable
class ChatEntry {
  const ChatEntry(this.role, this.text, {this.toolCalls = const [], this.incomplete, this.evidence = const []});
  final ChatRole role;
  final String text;
  final List<McToolCall> toolCalls;
  final String? incomplete;
  final List<McEvidence> evidence;
}

/// Why a Mission Control call failed, in words.
String describeMcError(int code, Map<String, dynamic>? j) {
  final reason = j?['reason'] as String?;
  return switch (reason) {
    'AI_UNAVAILABLE' =>
      'AI offline: no AI key on the backend (or no internet). Nothing was executed. Missions, simulation, diagnosis and the Offline AI still work.',
    'RATE_LIMITED' => 'Too many requests. Try again in a little while.',
    'MODEL_TIMEOUT' || 'RUN_DEADLINE_EXCEEDED' => 'The AI took too long to answer. Nothing was executed.',
    'MODEL_UNREACHABLE' || 'MODEL_PROVIDER_ERROR' || 'MODEL_RATE_LIMITED' || 'MODEL_AUTH_FAILED' =>
      'AI offline: the AI service cannot be reached right now ($reason; no internet?). Nothing was executed. The Offline AI still answers.',
    'MODEL_REFUSED' => 'The AI declined this request. Nothing was executed.',
    'MODEL_QUOTA_EXHAUSTED' => 'The AI quota for today is used up. Nothing was executed. Missions and simulations still work.',
    'MODEL_INVALID_OUTPUT' || 'MODEL_MAX_TOKENS' => 'The AI returned an unusable answer. Nothing was executed. Try rephrasing.',
    'MODEL_NOT_FOUND' || 'MODEL_BAD_REQUEST' => 'The AI model is misconfigured on the server ($reason). Nothing was executed.',
    'UNAUTHORIZED' => 'Not paired (or pairing revoked). Pair again in Settings → Connection.',
    'TELEMETRY_UNAVAILABLE' => 'Wallbox data is not fresh, so this cannot be activated.',
    'ACTIVE_FAULTS' => 'The wallbox reports faults. Resolve them first.',
    'ANOTHER_MISSION_ACTIVE' => 'Another mission is already active.',
    'INVALID_TRANSITION' => 'That step is not possible in the mission’s current state.',
    'SAFETY_CHECK_FAILED' => 'Blocked by a safety check: ${j?['detail'] ?? 'unknown'}.',
    'HARDWARE_INTEGRATION_DISABLED' => 'Physical actions from Mission Control are disabled on this server.',
    'EXPIRED' => 'This proposal expired. Ask again if it is still needed.',
    'INVALID_MISSION' => 'Invalid mission: ${(j?['errors'] as List?)?.join('; ') ?? ''}',
    _ => reason ?? 'Request failed ($code).',
  };
}

// ───────────────────────── State ─────────────────────────

/// Client state for AI Mission Control (backend: cloud/lib/mission_control.js).
/// Requires Internet pairing: the backend authorizes with the app token and
/// scopes everything to the paired wallbox.
class MissionControlState extends ChangeNotifier {
  MissionControlState({required this.settings, required this.http, this.cost, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now {
    settings.addListener(_onSettings);
    _paired = paired;
  }

  final AppSettings settings;
  final CloudHttp http;
  final CostTracker? cost;
  final DateTime Function() _clock;

  static const pollEvery = Duration(seconds: 20);
  static const agentTimeout = Duration(seconds: 90);

  bool _paired = false;
  bool loading = false;
  bool asking = false;
  String? error;
  McTelemetry? telemetry;
  bool aiAvailable = false;
  String actionsMode = 'simulate';
  List<McMission> missions = const [];
  /// Recent AI action proposals (pending first in the UI), with results.
  List<McProposal> proposals = const [];
  List<McProposal> get pendingProposals => proposals.where((p) => p.status == 'pending').toList();
  McDiagnosis? diagnosis;
  List<McAuditEntry> audit = const [];
  final List<ChatEntry> chat = [];
  DateTime? lastRefresh;
  Timer? _poll;
  int _watchers = 0;

  bool get paired => (settings.cloudToken ?? '').isNotEmpty && settings.cloudUrl.isNotEmpty;

  /// The mission most relevant to the charging screen.
  McMission? get focusMission {
    for (final s in const ['ACTIVE', 'NEEDS_INTERVENTION', 'PAUSED', 'AWAITING_APPROVAL']) {
      for (final m in missions) {
        if (m.status == s) return m;
      }
    }
    return null;
  }

  void _onSettings() {
    if (paired != _paired) {
      _paired = paired;
      missions = const [];
      proposals = const [];
      telemetry = null;
      error = null;
      notifyListeners();
      if (_paired) unawaited(refresh());
    }
  }

  Uri _u(String path) {
    final base = Uri.parse(settings.cloudUrl);
    return base.replace(path: '${base.path.replaceAll(RegExp(r'/$'), '')}$path');
  }

  Future<(int, Map<String, dynamic>?)> _req(String method, String path, {Map<String, dynamic>? body, Duration? timeout}) async {
    try {
      return await http.request(method, _u(path), bearer: settings.cloudToken, body: body, timeout: timeout);
    } catch (_) {
      return (0, <String, dynamic>{'reason': 'Cloud unreachable. Check the internet connection.'});
    }
  }

  /// Screens call watch()/unwatch(): polling runs only while someone looks.
  void watch() {
    _watchers++;
    if (_watchers == 1) {
      unawaited(refresh());
      _poll = Timer.periodic(pollEvery, (_) => refresh());
    }
  }

  void unwatch() {
    _watchers = (_watchers - 1).clamp(0, 1 << 30);
    if (_watchers == 0) {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> refresh() async {
    if (!paired || loading) return;
    loading = true;
    notifyListeners();
    final (code, j) = await _req('GET', '/api/app/mc/overview');
    loading = false;
    if (code == 200 && j != null) {
      error = null;
      telemetry = McTelemetry.fromJson(_m(j['telemetry']));
      aiAvailable = j['aiAvailable'] == true;
      actionsMode = j['actionsMode'] as String? ?? 'simulate';
      final (c2, j2) = await _req('GET', '/api/app/missions');
      if (c2 == 200) missions = _l(j2?['missions']).map(McMission.new).toList();
      final (c3, j3) = await _req('GET', '/api/app/actions');
      proposals = c3 == 200 ? _l(j3?['actions']).map(McProposal.new).toList() : _l(j['actions']).map(McProposal.new).toList();
      lastRefresh = _clock();
    } else {
      error = describeMcError(code, j);
    }
    notifyListeners();
  }

  /// Sends the user-entered vehicle data and the current marginal tariff rate.
  Future<void> pushProfile() async {
    final rate = cost?.snapshot.ratePerKwh;
    await _req('POST', '/api/app/profile', body: {
      'tzOffsetMin': _clock().timeZoneOffset.inMinutes,
      'vehicle': {
        'batteryCapacityKwh': ?settings.vehicleCapacityKwh,
        'efficiencyKmPerKwh': ?settings.vehicleKmPerKwh,
        'chargingEfficiencyPct': ?settings.chargingEfficiencyPct,
      },
      if (rate != null)
        'tariff': {
          'type': 'FLAT',
          'pricePerKwh': rate,
          'currency': 'EGP',
          'note': 'Marginal rate of the current monthly bracket (tiered tariff, not time-of-use).',
        },
    });
  }

  Future<void> ask(String text) async {
    await askOnce(text);
  }

  /// Sends one question to the agent and returns the reply entry (also added
  /// to the chat), or null when nothing was sent.
  /// Backend agent as the Gemini path of [SmartChargeAi] (Demo Mode). Returns a
  /// failure instead of text when not paired / not configured / failed, so the
  /// caller falls back to the offline engine.
  Future<GeminiReply> askGemini(String prompt) async {
    if (!paired) return const GeminiReply.failed('NOT_PAIRED');
    if (asking) return const GeminiReply.failed('BUSY');
    final e = await askOnce(prompt);
    if (e == null) return const GeminiReply.failed('FAILED');
    if (e.role == ChatRole.error) return GeminiReply.failed((e.text.contains('no AI key') || e.text.contains('not configured')) ? 'NOT_CONFIGURED' : 'FAILED');
    return e.text.trim().isEmpty ? const GeminiReply.failed('FAILED') : GeminiReply.ok(e.text);
  }

  Future<ChatEntry?> askOnce(String text) async {
    final q = text.trim();
    if (q.isEmpty || asking || !paired) return null;
    final history = [
      for (final e in chat.where((e) => e.role != ChatRole.error).toList().reversed.take(6).toList().reversed)
        {'role': e.role == ChatRole.user ? 'user' : 'assistant', 'text': e.text},
    ];
    chat.add(ChatEntry(ChatRole.user, q));
    asking = true;
    notifyListeners();
    await pushProfile();
    final (code, j) = await _req('POST', '/api/app/agent',
        body: {'message': q, 'history': history, 'tzOffsetMin': _clock().timeZoneOffset.inMinutes}, timeout: agentTimeout);
    asking = false;
    final tools = _l(j?['toolCalls']).map(McToolCall.fromJson).toList();
    final ChatEntry entry;
    if (code == 200 && j?['ok'] == true) {
      entry = ChatEntry(ChatRole.assistant, (j!['reply'] as String?) ?? '',
          toolCalls: tools, incomplete: j['incomplete'] as String?, evidence: _l(j['evidence']).map(McEvidence.fromJson).toList());
    } else {
      entry = ChatEntry(ChatRole.error, describeMcError(code, j), toolCalls: tools);
    }
    chat.add(entry);
    notifyListeners();
    await refresh();
    return entry;
  }

  /// Returns null on success, else a user-facing error.
  Future<String?> _act(String path, Map<String, dynamic> body) async {
    final (code, j) = await _req('POST', path, body: body);
    final e = code == 200 ? null : describeMcError(code, j);
    await refresh();
    return e;
  }

  Future<String?> createMission(Map<String, dynamic> spec) async {
    await pushProfile();
    return _act('/api/app/missions', {'spec': spec});
  }

  Future<String?> transition(String id, String action) => _act('/api/app/missions/transition', {'id': id, 'action': action});
  Future<String?> decide(String proposalId, String decision) =>
      _act('/api/app/actions/decide', {'proposalId': proposalId, 'decision': decision});

  Future<String?> runDiagnosis() async {
    final (code, j) = await _req('GET', '/api/app/diagnosis');
    if (code != 200) return describeMcError(code, j);
    diagnosis = McDiagnosis.fromJson(_m(j?['diagnosis']));
    notifyListeners();
    return null;
  }

  Future<String?> loadAudit() async {
    final (code, j) = await _req('GET', '/api/app/audit');
    if (code != 200) return describeMcError(code, j);
    audit = _l(j?['audit']).map(McAuditEntry.new).toList();
    notifyListeners();
    return null;
  }

  @override
  void dispose() {
    _poll?.cancel();
    settings.removeListener(_onSettings);
    super.dispose();
  }
}
