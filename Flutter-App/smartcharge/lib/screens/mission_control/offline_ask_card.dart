import 'package:flutter/material.dart';

import '../../ai/ai_answer.dart';
import '../../ai/offline_ai.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/tokens.dart';
import '../../l10n/l10n.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/surfaces.dart';

/// Ask a question without pairing: Gemini when reachable, else the Offline AI.
/// Text only — never an action.
class OfflineAskCard extends StatefulWidget {
  const OfflineAskCard({super.key});

  @override
  State<OfflineAskCard> createState() => _OfflineAskCardState();
}

class _OfflineAskCardState extends State<OfflineAskCard> {
  final _c = TextEditingController();
  final List<(String, AiAnswer)> _history = [];
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _ask([String? q]) async {
    final text = (q ?? _c.text).trim();
    if (text.isEmpty || _busy) return;
    _c.clear();
    setState(() => _busy = true);
    final s = context.settings;
    final a = await context.ai.ask(
      text,
      AiFacts(tariff: s.tariff, monthToDateKwh: context.cost.snapshot.totalKwh, capacityKwh: s.vehicleCapacityKwh),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _history.add((text, a));
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final ar = context.lang == AppLanguage.ar;
    return AppCard(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (q, a) in _history.reversed.take(3).toList().reversed) ...[
          Text(q, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          AiSourceBadge(source: a.source),
          const SizedBox(height: 2),
          Directionality(
            textDirection: a.lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            child: RevealText(a.text, style: t.bodyMedium, reduceMotion: context.settings.reduceEffects),
          ),
          const Divider(height: Space.lg),
        ],
        if (_busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: TypingIndicator()),
        Wrap(spacing: Space.sm, runSpacing: 4, children: [
          for (final q in ar
              ? const ['إيه هي شريحة 650؟', 'ليه الشحن وقف؟', 'إيه اللي النظام مايقدرش يعمله؟']
              : const ['What is the 650 kWh cliff?', 'Why did charging stop?', 'What can the system not do?'])
            ActionChip(label: Text(q, style: const TextStyle(fontSize: 12)), onPressed: _busy ? null : () => _ask(q)),
        ]),
        const SizedBox(height: Space.sm),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('offline-ask-input'),
              controller: _c,
              onSubmitted: (_) => _ask(),
              decoration: InputDecoration(isDense: true, hintText: ar ? 'اسأل…' : 'Ask…', border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: Space.sm),
          IconButton.filled(onPressed: _busy ? null : _ask, icon: const Icon(Icons.send_rounded)),
        ]),
      ]),
    );
  }
}
