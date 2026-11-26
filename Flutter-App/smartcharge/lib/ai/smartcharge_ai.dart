// SmartCharge AI service with automatic fallback (Demo Mode, 2026-11-18).
//
// One entry point for every explanation in the app (Assistant questions, Twin
// scenarios, missions, Edge-AI alerts, simulated runs):
//
//   1. Gemini (online) — the backend agent, when the app is paired, the server
//      has a key and the reply arrives within [geminiTimeout] (8 s).
//   2. Offline SmartCharge AI (on-device) — otherwise: not configured,
//      timeout, offline, or an error. Built from the same computed data.
//
// The answer always says which one produced it ([AiAnswer.source]); an
// offline answer is never presented as Gemini. Neither path can execute
// anything.
//
// Pure Dart (the Gemini call is injected).

import 'dart:async';

import 'ai_answer.dart';
import 'offline_ai.dart';

/// Sends a prompt to the backend agent. Returns the reply text, or null when
/// the agent is not available (not paired / not configured). Throws or
/// returns null on failure.
typedef GeminiAsk = Future<GeminiReply> Function(String prompt);

class GeminiReply {
  const GeminiReply.ok(this.text) : failure = null;
  const GeminiReply.failed(this.failure) : text = null;
  final String? text;

  /// NOT_CONFIGURED | NOT_PAIRED | OFFLINE | FAILED
  final String? failure;
}

class SmartChargeAi {
  SmartChargeAi({this.gemini, this.offline = const OfflineSmartChargeAi(), this.geminiTimeout = const Duration(seconds: 8)});

  /// null = no backend agent wired (tests, Simulation without pairing).
  final GeminiAsk? gemini;
  final OfflineSmartChargeAi offline;
  final Duration geminiTimeout;

  /// Last reason Gemini was skipped (for diagnostics / the source tooltip).
  String? lastFallbackReason;

  /// Tries Gemini with [prompt]; on any failure answers with [offlineAnswer].
  Future<AiAnswer> explain({required String prompt, required String Function() offlineAnswer, required String lang}) async {
    final g = gemini;
    if (g != null) {
      try {
        final r = await g(_withLanguage(prompt, lang)).timeout(geminiTimeout);
        final t = r.text == null ? null : plainText(r.text!);
        if (t != null && t.isNotEmpty) {
          lastFallbackReason = null;
          return AiAnswer(t, AiSource.gemini, lang: lang);
        }
        lastFallbackReason = r.failure ?? 'FAILED';
      } on TimeoutException {
        lastFallbackReason = 'TIMEOUT';
      } catch (_) {
        lastFallbackReason = 'OFFLINE';
      }
    } else {
      lastFallbackReason = 'NOT_CONFIGURED';
    }
    String text;
    try {
      text = offlineAnswer();
    } catch (_) {
      text = lang == 'ar'
          ? 'تعذّر إنشاء الشرح الآن. النتائج المحسوبة أعلاه صحيحة ولم تتغير.'
          : 'The explanation could not be generated right now. The computed results above are correct and unchanged.';
    }
    return AiAnswer(text, AiSource.offline, lang: lang, fallbackReason: lastFallbackReason);
  }

  /// Free-form question (Assistant / tour): Gemini first, then the offline Q&A.
  Future<AiAnswer> ask(String question, AiFacts facts) {
    final lang = OfflineSmartChargeAi.detectLanguage(question);
    // Hardware capability questions always get the fixed facts, never a model answer.
    final topic = OfflineSmartChargeAi.topicOf(question);
    if (topic == AiTopic.capability || topic == AiTopic.cannotDo) {
      lastFallbackReason = 'FIXED_FACTS';
      return Future.value(AiAnswer(offline.answer(question, facts, lang: lang).text, AiSource.offline, lang: lang, fallbackReason: 'FIXED_FACTS'));
    }
    return explain(prompt: question, offlineAnswer: () => offline.answer(question, facts, lang: lang).text, lang: lang);
  }

  static String _withLanguage(String prompt, String lang) => lang == 'ar'
      ? '$prompt\nAnswer in Arabic (Egyptian dialect is fine), plain text, no markdown.'
      : '$prompt\nAnswer in plain text, no markdown.';

  /// Gemini sometimes answers in markdown; the app shows plain text.
  static String plainText(String s) => s
      .replaceAll(RegExp(r'\*\*|__'), '')
      .replaceAll('`', '')
      .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
      .replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ')
      .trim();
}
