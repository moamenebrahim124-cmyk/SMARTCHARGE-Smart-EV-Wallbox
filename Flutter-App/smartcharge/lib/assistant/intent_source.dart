// Where intents come from: the backend's Gemini extraction
// (POST /api/app/assistant). The API key lives only in the backend
// environment; the app sends the user's text and receives validated JSON.
//
// The HTTP call is injected ([JsonPost]) so this package never imports the
// cloud wallbox service or any physical command path.

import 'assistant_intent.dart';

sealed class IntentOutcome {
  const IntentOutcome();
}

class IntentOk extends IntentOutcome {
  const IntentOk(this.response);
  final IntentResponse response;
}

class IntentFailed extends IntentOutcome {
  const IntentFailed(this.code);

  /// Reason code (AI_UNAVAILABLE, NOT_PAIRED, MODEL_*, EVENT_NOT_ALLOWED, NETWORK …).
  final String code;

  /// The AI cannot be used until something is configured → keep the manual form open.
  bool get unavailable => const {
        'AI_UNAVAILABLE', 'NOT_PAIRED', 'UNAUTHORIZED', 'MODEL_AUTH_FAILED', 'MODEL_BAD_REQUEST', 'MODEL_NOT_FOUND', 'MODEL_QUOTA_EXHAUSTED',
      }.contains(code);
}

abstract interface class IntentSource {
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin});
}

/// POST with a JSON body → (status, decoded body). Throws on network failure.
typedef JsonPost = Future<(int, Map<String, dynamic>?)> Function(Map<String, dynamic> body);

class CloudIntentSource implements IntentSource {
  CloudIntentSource({required this.post, required this.paired});
  final JsonPost post;
  final bool Function() paired;

  @override
  Future<IntentOutcome> extract(String message, {List<GoalField> pending = const [], int? tzOffsetMin}) async {
    if (!paired()) return const IntentFailed('NOT_PAIRED');
    int code;
    Map<String, dynamic>? j;
    try {
      (code, j) = await post({
        'message': message,
        if (pending.where((f) => f.onWire).isNotEmpty) 'pendingFields': [for (final f in pending) if (f.onWire) f.wire],
        'tzOffsetMin': ?tzOffsetMin,
      });
    } catch (_) {
      return const IntentFailed('NETWORK');
    }
    if (code != 200 || j == null) return IntentFailed((j?['reason'] as String?) ?? (code == 0 ? 'NETWORK' : 'HTTP_$code'));
    try {
      return IntentOk(parseIntentResponse(j));
    } on IntentFormatException catch (e) {
      return IntentFailed(e.code);
    }
  }
}
