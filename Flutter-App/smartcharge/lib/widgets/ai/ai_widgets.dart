import 'dart:async';

import 'package:flutter/material.dart';

import '../../ai/ai_answer.dart';

/// Small badge naming who wrote an AI answer: "Gemini" or "Offline AI".
class AiSourceBadge extends StatelessWidget {
  const AiSourceBadge({super.key, required this.source});
  final AiSource source;

  static const geminiColor = Color(0xFF7FB7FF);
  static const offlineColor = Color(0xFF34C3A0);

  @override
  Widget build(BuildContext context) {
    final c = source == AiSource.gemini ? geminiColor : offlineColor;
    return Semantics(
      label: 'Answer source: ${source.badge}',
      child: Container(
        key: Key('ai-source-${source.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.withValues(alpha: 0.55)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(source == AiSource.gemini ? Icons.cloud_outlined : Icons.offline_bolt_outlined, size: 12, color: c),
          const SizedBox(width: 4),
          Text(source.badge, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c, letterSpacing: 0.3)),
        ]),
      ),
    );
  }
}

/// Streaming-style reveal of an answer (word by word). Shows the full text at
/// once when animations are disabled (OS reduce-motion / "Reduce effects").
class RevealText extends StatefulWidget {
  const RevealText(this.text, {super.key, this.style, this.wordDelay = const Duration(milliseconds: 22), this.reduceMotion = false});
  final String text;
  final TextStyle? style;
  final Duration wordDelay;
  final bool reduceMotion;

  @override
  State<RevealText> createState() => _RevealTextState();
}

class _RevealTextState extends State<RevealText> {
  Timer? _timer;
  int _shown = 0;
  late List<String> _words;

  @override
  void initState() {
    super.initState();
    _words = widget.text.split(RegExp(r'(?<=\s)'));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _start();
  }

  @override
  void didUpdateWidget(RevealText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) {
      _words = widget.text.split(RegExp(r'(?<=\s)'));
      _shown = 0;
      _start();
    }
  }

  void _start() {
    _timer?.cancel();
    final reduce = widget.reduceMotion || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (reduce || _words.length <= 1) {
      _shown = _words.length;
      return;
    }
    _timer = Timer.periodic(widget.wordDelay, (t) {
      if (!mounted) return t.cancel();
      setState(() => _shown = (_shown + 2).clamp(0, _words.length));
      if (_shown >= _words.length) t.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The full text is laid out from the start (no jumping); unrevealed words are transparent.
    final shown = _words.take(_shown).join();
    final rest = _words.skip(_shown).join();
    return SelectableText.rich(
      TextSpan(style: widget.style, children: [
        TextSpan(text: shown),
        if (rest.isNotEmpty) TextSpan(text: rest, style: const TextStyle(color: Colors.transparent)),
      ]),
      semanticsLabel: widget.text,
    );
  }
}

/// Three pulsing dots while the AI is answering.
class TypingIndicator extends StatefulWidget {
  const TypingIndicator({super.key, this.color});
  final Color? color;

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    return Semantics(
      label: 'AI is typing',
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < 3; i++)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: 0.3 + 0.7 * (((_c.value * 3 - i) % 3) < 1 ? 1 - ((_c.value * 3 - i) % 1) : 0.0)),
              ),
            ),
        ]),
      ),
    );
  }
}
