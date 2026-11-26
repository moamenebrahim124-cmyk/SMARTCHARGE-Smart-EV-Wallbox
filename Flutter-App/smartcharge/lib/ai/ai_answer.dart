// One AI answer with where it came from (Demo Mode, 2026-11-18).
//
// Every answer shown in the app carries its source badge: "Gemini" (the
// backend agent answered within the timeout) or "Offline AI" (the on-device
// SmartCharge engine). An offline answer is never labelled Gemini.
//
// Pure Dart.

enum AiSource {
  gemini('Gemini'),
  offline('Offline AI');

  const AiSource(this.badge);

  /// Text of the badge shown next to the answer.
  final String badge;
}

class AiAnswer {
  const AiAnswer(this.text, this.source, {this.lang = 'en', this.fallbackReason});

  final String text;
  final AiSource source;
  final String lang;

  /// Why Gemini was not used (NOT_CONFIGURED, TIMEOUT, OFFLINE, FAILED); null when Gemini answered.
  final String? fallbackReason;

  bool get isGemini => source == AiSource.gemini;
}
