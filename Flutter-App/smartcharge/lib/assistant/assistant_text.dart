// What the assistant says — deterministic, English and Arabic.
//
// Every number in these texts comes from a [PlanResult] (Digital Twin) or the
// user's own goal. No model text is ever shown as an explanation, so the
// assistant cannot state a number that was not computed.
//
// Pure Dart: no Flutter, no services.

import 'assistant_intent.dart';
import 'charging_planner.dart';
import 'goal.dart';

bool _ar(String lang) => lang == 'ar';

String _n(double v, [int d = 1]) => v.toStringAsFixed(d);
String _two(int v) => v.toString().padLeft(2, '0');
String hhmm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

/// "today 23:10" / "tomorrow 06:40" / "2026-11-01 07:00" relative to [now].
String when(DateTime t, DateTime now, String lang) {
  final d = DateTime(t.year, t.month, t.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  final day = switch (d) {
    0 => _ar(lang) ? 'اليوم' : 'today',
    1 => _ar(lang) ? 'غدًا' : 'tomorrow',
    _ => '${t.year}-${_two(t.month)}-${_two(t.day)}',
  };
  return '$day ${hhmm(t)}';
}

String duration(Duration d, String lang) {
  final h = d.inHours, m = d.inMinutes % 60;
  if (_ar(lang)) return h > 0 ? '$h س $m د' : '$m د';
  return h > 0 ? '$h h $m min' : '$m min';
}

String planTitle(PlanOption o, String lang) => switch (o.kind) {
      PlanKind.now => _ar(lang) ? 'ابدأ الآن' : 'Start now',
      PlanKind.later => _ar(lang) ? 'ابدأ الساعة ${hhmm(o.start)}' : 'Start at ${hhmm(o.start)}',
      PlanKind.earlierStart => _ar(lang) ? 'ابدأ أبكر (${hhmm(o.start)})' : 'Start earlier (${hhmm(o.start)})',
      PlanKind.higherSetting =>
        _ar(lang) ? 'اضبط الشاحن يدويًا على ${_n(o.chargerSettingA, 0)} أمبير' : 'Set the charger to ${_n(o.chargerSettingA, 0)} A by hand',
      PlanKind.lowerTarget => o.targetSocPct != null
          ? (_ar(lang) ? 'هدف أقل: ${_n(o.targetSocPct!, 0)}%' : 'Lower target: ${_n(o.targetSocPct!, 0)} %')
          : (_ar(lang) ? 'هدف أقل: ${_n(o.acWh / 1000)} ك.و.س' : 'Lower target: ${_n(o.acWh / 1000)} kWh'),
    };

String pauseRiskLabel(PauseRisk r, String lang) => switch (r) {
      PauseRisk.none => _ar(lang) ? 'لا يُتوقع إيقاف' : 'none expected',
      PauseRisk.possible => _ar(lang) ? 'محتمل (قريب من الحد)' : 'possible (close to the limit)',
      PauseRisk.likely => _ar(lang) ? 'مرجّح' : 'likely',
    };

// ───────────────────────── Questions + errors ─────────────────────────

String fieldQuestion(GoalField f, String lang) => switch (f) {
      GoalField.currentSocPct => _ar(lang)
          ? 'ما نسبة شحن البطارية الآن؟ (كما تظهر في السيارة — الصندوق لا يستطيع قراءتها)'
          : 'What is the battery % now? (as shown in the car — the box cannot read it)',
      GoalField.targetSocPct => _ar(lang)
          ? 'ما النسبة التي تريد الوصول إليها؟ (أو كم كيلوواط ساعة تريد إضافتها)'
          : 'What battery % do you want to reach? (or how many kWh to add)',
      GoalField.batteryCapacityKwh => _ar(lang)
          ? 'ما السعة القابلة للاستخدام للبطارية بالكيلوواط ساعة؟'
          : 'What is the usable battery capacity in kWh?',
      GoalField.targetKwh => _ar(lang) ? 'كم كيلوواط ساعة تريد إضافتها من الشبكة؟' : 'How many kWh do you want to add from the grid?',
      GoalField.deadline => _ar(lang)
          ? 'متى تحتاج السيارة جاهزة؟ (أو قل "بدون موعد")'
          : 'When do you need the car ready? (or say "no deadline")',
      GoalField.chargerSettingA => _ar(lang)
          ? 'على كم أمبير مضبوط الشاحن المحمول؟ (6–20 أمبير)'
          : 'What current is the portable charger set to? (6–20 A)',
      GoalField.compareStart => _ar(lang) ? 'ما وقت البدء المتأخر الذي تريد مقارنته؟' : 'Which later start time should I compare with starting now?',
    };

String fieldName(GoalField f, String lang) => switch (f) {
      GoalField.currentSocPct => _ar(lang) ? 'النسبة الحالية' : 'current SoC',
      GoalField.targetSocPct => _ar(lang) ? 'النسبة المطلوبة' : 'target SoC',
      GoalField.batteryCapacityKwh => _ar(lang) ? 'سعة البطارية' : 'battery capacity',
      GoalField.targetKwh => _ar(lang) ? 'الطاقة المطلوبة' : 'target energy',
      GoalField.deadline => _ar(lang) ? 'موعد الجاهزية' : 'deadline',
      GoalField.chargerSettingA => _ar(lang) ? 'ضبط الشاحن' : 'charger setting',
      GoalField.compareStart => _ar(lang) ? 'وقت البدء المتأخر' : 'later start',
    };

String goalErrorText(GoalError e, String lang) {
  final name = fieldName(e.field, lang);
  return switch (e.code) {
    GoalErrorCode.outOfRange => _ar(lang)
        ? '$name يجب أن تكون بين ${_n(e.min!, 0)} و${_n(e.max!, 0)} ${e.unit} (القيمة: ${e.value}).'
        : '$name must be between ${_n(e.min!, 0)} and ${_n(e.max!, 0)} ${e.unit} (got ${e.value}).',
    GoalErrorCode.targetNotAboveCurrent => _ar(lang)
        ? 'النسبة المطلوبة (${e.value}%) يجب أن تكون أعلى من النسبة الحالية (${_n(e.min!, 0)}%).'
        : 'The target (${e.value} %) must be higher than the current level (${_n(e.min!, 0)} %).',
    GoalErrorCode.deadlinePassed => _ar(lang) ? '$name في الماضي — اختر وقتًا قادمًا.' : 'The $name is in the past — choose a future time.',
    GoalErrorCode.contradictory => e.field == GoalField.targetKwh
        ? (_ar(lang)
            ? 'هدف النسبة يحتاج نحو ${_n(e.min as double)} ك.و.س لكنك ذكرت ${e.value} ك.و.س. أيهما تقصد؟'
            : 'The SoC goal needs about ${_n(e.min as double)} kWh but you said ${e.value} kWh. Which one do you mean?')
        : (_ar(lang) ? 'وقت البدء المتأخر يجب أن يكون قبل موعد الجاهزية.' : 'The later start must be before the deadline.'),
    GoalErrorCode.ambiguousTime => _ar(lang) ? 'صباحًا أم مساءً؟' : 'Morning or evening?',
    GoalErrorCode.unverified => _ar(lang)
        ? 'لم أجد قيمة $name في رسالتك — اكتبها من فضلك.'
        : "I couldn't find the $name in your message — please type it.",
  };
}

/// Fallback notice (Gemini unavailable / misconfigured / rejected output).
String aiNotice(String code, String lang) {
  final why = switch (code) {
    'AI_UNAVAILABLE' => _ar(lang) ? 'المساعد الذكي غير مُعدّ على الخادم.' : 'The AI assistant is not configured on the server.',
    'NOT_PAIRED' => _ar(lang) ? 'التطبيق غير مقترن بالخادم السحابي.' : 'The app is not paired with the cloud backend.',
    'MODEL_AUTH_FAILED' || 'MODEL_BAD_REQUEST' || 'MODEL_NOT_FOUND' =>
      _ar(lang) ? 'إعداد نموذج Gemini على الخادم غير صحيح (المفتاح أو النموذج).' : 'Gemini is misconfigured on the server (key or model).',
    'MODEL_QUOTA_EXHAUSTED' => _ar(lang) ? 'انتهت حصة الذكاء الاصطناعي لليوم.' : "Today's AI quota is used up.",
    'MODEL_RATE_LIMITED' || 'RATE_LIMITED' => _ar(lang) ? 'طلبات كثيرة — انتظر دقيقة.' : 'Too many requests — wait a minute.',
    'MODEL_INVALID_OUTPUT' => _ar(lang) ? 'رد الذكاء الاصطناعي غير صالح وتم تجاهله.' : 'The AI returned an invalid answer; it was ignored.',
    'EVENT_NOT_ALLOWED' => _ar(lang) ? 'هذا الحدث غير مسموح في المحاكي.' : 'That simulator event is not allowed.',
    'MODEL_TIMEOUT' || 'MODEL_UNREACHABLE' || 'MODEL_PROVIDER_ERROR' || 'NETWORK' =>
      _ar(lang) ? 'خدمة الذكاء الاصطناعي غير متاحة الآن.' : 'The AI service is unavailable right now.',
    _ => _ar(lang) ? 'تعذّر استخدام الذكاء الاصطناعي ($code).' : 'The AI could not be used ($code).',
  };
  return _ar(lang)
      ? '$why استخدم نموذج الهدف اليدوي — نفس التحقق ونفس حسابات التوأم الرقمي.'
      : '$why Use the manual goal form — same validation, same Digital Twin numbers.';
}

// ───────────────────────── Plan explanations ─────────────────────────

String socCaveat(String lang) => _ar(lang)
    ? 'نسبة الشحن الناتجة تقريبية (تقريباً): تتغير مع الكفاءة وتباطؤ الشحن قرب الامتلاء ودرجة الحرارة، والصندوق لا يقرأ بطارية السيارة.'
    : 'The resulting SoC is ≈ approximate: it drifts with efficiency, end-of-charge taper and temperature, and the box cannot read the battery.';

String tariffCaveat(String lang) => _ar(lang)
    ? 'التعريفة شرائح حسب استهلاك المنزل الشهري — لا يوجد سعر أرخص ليلًا، فالشحن الآن أو لاحقًا في نفس الشهر بنفس التكلفة.'
    : 'The tariff is tiered by monthly household kWh — there is no off-peak price, so now or later in the same month costs the same.';

String virtualOnly(String lang) =>
    _ar(lang) ? 'تنفيذ افتراضي فقط — المحاكي، بدون أي تحكم في العتاد الحقيقي.' : 'VIRTUAL EXECUTION ONLY — Simulator, no real hardware control.';

String assumptionsLine(PlanResult r, String lang) {
  final c = r.context;
  final eff = _n(c.assumptions.chargerEfficiency * 100, 0);
  final pf = c.assumptions.powerFactor.toStringAsFixed(2);
  final v = _n(c.nominalVoltageV, 0);
  return _ar(lang)
      ? 'الافتراضات: كفاءة الشاحن $eff% · معامل القدرة $pf · جهد اسمي $v فولت · حمل المنزل من ملف المحاكاة · حد ${_n(c.houseLimitA, 0)} أمبير.'
      : 'Assumptions: charger efficiency $eff % · power factor $pf · nominal $v V · house load from the simulated profile · limit ${_n(c.houseLimitA, 0)} A.';
}

String optionLine(PlanOption o, DateTime now, String lang) {
  final kwh = _n(o.acWh / 1000);
  final cost = _n(o.costEgp, 2);
  final soc = o.endSocEstimatePct == null ? '' : (_ar(lang) ? ' ≈ ${_n(o.endSocEstimatePct!, 0)}% (تقريباً)' : ' ≈ ${_n(o.endSocEstimatePct!, 0)} % (≈ approx.)');
  final pauses = o.pauseCount > 0
      ? (_ar(lang)
          ? '، مع إيقاف متوقع ${duration(o.expectedPause, lang)} بسبب حمل المنزل → ${when(o.completionWithPauses, now, lang)}'
          : ', with ~${duration(o.expectedPause, lang)} of expected house-load pauses → ${when(o.completionWithPauses, now, lang)}')
      : '';
  final ok = o.meetsDeadline == null ? '' : (o.meetsDeadline! ? (_ar(lang) ? ' ✓ قبل الموعد' : ' ✓ before the deadline') : (_ar(lang) ? ' ✗ بعد الموعد' : ' ✗ misses the deadline'));
  return _ar(lang)
      ? '• ${planTitle(o, lang)}: ${_n(o.chargerSettingA, 0)} أمبير، $kwh ك.و.س من الشبكة$soc، ${duration(o.duration, lang)}، ينتهي ${when(o.completion, now, lang)}$pauses، التكلفة $cost جنيه.$ok'
      : '• ${planTitle(o, lang)}: ${_n(o.chargerSettingA, 0)} A, $kwh kWh from the grid$soc, ${duration(o.duration, lang)}, done ${when(o.completion, now, lang)}$pauses, cost $cost EGP.$ok';
}

String _note(PlanNote n, PlanResult r, String lang) {
  final now = r.context.now;
  return switch (n.kind) {
    PlanNoteKind.sameCost => _ar(lang)
        ? 'التكلفة متطابقة (${_n(n.value!, 2)} جنيه): لا توجد تسعيرة حسب الوقت.'
        : 'Identical cost (${_n(n.value!, 2)} EGP): there is no time-of-use pricing.',
    PlanNoteKind.costDiffersNewMonth => _ar(lang)
        ? 'التكلفة تختلف بـ ${_n(n.value!, 2)} جنيه فقط لأن البدء المتأخر يقع في شهر فوترة جديد (يبدأ ${when(n.time!, now, lang)}) وعداد الشهر يبدأ من الصفر.'
        : 'The cost differs by ${_n(n.value!, 2)} EGP only because the later start falls in a new billing month (from ${when(n.time!, now, lang)}), where the monthly count starts again.',
    PlanNoteKind.costDiffersTier => _ar(lang)
        ? 'التكلفة تختلف بـ ${_n(n.value!, 2)} جنيه بسبب اختلاف استهلاك الشهر عند البدء.'
        : 'The cost differs by ${_n(n.value!, 2)} EGP because the month-to-date consumption differs at the start.',
    PlanNoteKind.tierCrossing => _ar(lang)
        ? 'الجلسة تتخطى حد شريحة ${_n(n.value!, 0)} ك.و.س — التكلفة تشمل أثر الانتقال لشريحة أعلى (الفاتورة مع الجلسة − بدونها).'
        : 'This session crosses the ${_n(n.value!, 0)} kWh tier limit — the cost includes that (bill with the session − bill without it).',
    PlanNoteKind.pauseBreaksDeadline => _ar(lang)
        ? 'بدون إيقاف كانت الخطة ستلحق الموعد، لكن إيقافات حمل المنزل المتوقعة تؤخرها.'
        : 'Without pauses this plan would make it, but the expected house-load pauses delay it past the deadline.',
    PlanNoteKind.earlierStartInPast => _ar(lang)
        ? 'للوصول للهدف كان يجب البدء قبل ${when(n.time!, now, lang)} — وهذا مضى.'
        : 'To reach the target the charge would have had to start by ${when(n.time!, now, lang)} — that has passed.',
  };
}

/// Explanation of a computed result for [kind]. Uses only [r]'s numbers.
String planExplanation(PlanResult r, AssistantIntentKind kind, String lang) {
  final now = r.context.now;
  final g = r.goal;
  final goalText = g.targetSocPct != null
      ? (_ar(lang)
          ? 'الهدف: من ${_n(g.currentSocPct!, 0)}% إلى ${_n(g.targetSocPct!, 0)}% لبطارية ${_n(g.batteryCapacityKwh!, 0)} ك.و.س = ${_n(r.requiredAcWh / 1000)} ك.و.س من الشبكة (بكفاءة ${_n(r.context.assumptions.chargerEfficiency * 100, 0)}%).'
          : 'Goal: ${_n(g.currentSocPct!, 0)} % → ${_n(g.targetSocPct!, 0)} % of ${_n(g.batteryCapacityKwh!, 0)} kWh = ${_n(r.requiredAcWh / 1000)} kWh from the grid (at ${_n(r.context.assumptions.chargerEfficiency * 100, 0)} % efficiency).')
      : (_ar(lang) ? 'الهدف: ${_n(r.requiredAcWh / 1000)} ك.و.س من الشبكة.' : 'Goal: ${_n(r.requiredAcWh / 1000)} kWh from the grid.');
  final dl = r.deadline == null ? '' : (_ar(lang) ? ' الموعد: ${when(r.deadline!, now, lang)}.' : ' Deadline: ${when(r.deadline!, now, lang)}.');
  final lines = <String>['$goalText$dl'];

  final main = r.options.where((o) => o.kind == PlanKind.now || o.kind == PlanKind.later).toList();
  for (final o in main) {
    lines.add(optionLine(o, now, lang));
  }
  if (kind == AssistantIntentKind.estimateCost && main.isNotEmpty) {
    final o = main.first;
    lines.add(_ar(lang)
        ? 'التكلفة = فاتورة الشهر مع الجلسة − بدونها، من ${_n(o.monthToDateAtStart, 0)} ك.و.س استهلاك هذا الشهر: ${_n(o.costEgp, 2)} جنيه.'
        : 'Cost = monthly bill with the session − bill without it, from ${_n(o.monthToDateAtStart, 0)} kWh used this month: ${_n(o.costEgp, 2)} EGP.');
  }
  for (final n in r.notes) {
    lines.add(_note(n, r, lang));
  }
  if (!r.targetFeasible && r.deadline != null) {
    lines.add(_ar(lang) ? 'لا يمكن الوصول للهدف قبل الموعد. البدائل المحسوبة:' : 'The target cannot be reached before the deadline. Computed alternatives:');
  } else if (r.alternatives.isNotEmpty) {
    lines.add(_ar(lang) ? 'بديل محسوب:' : 'Computed alternative:');
  }
  for (final o in r.alternatives) {
    lines.add(optionLine(o, now, lang));
  }
  if (r.options.any((o) => o.kind == PlanKind.higherSetting)) {
    lines.add(_ar(lang)
        ? 'رفع التيار يعني أن تغيّر الضبط بيدك على الشاحن المحمول — الصندوق لا يستطيع تغيير التيار.'
        : 'A higher setting means you change it by hand on the portable charger — the box cannot change the current.');
  }
  if (r.recommendedId != null && main.length > 1) {
    lines.add(_ar(lang)
        ? 'المقترح: ${planTitle(r.option(r.recommendedId!)!, lang)} — ينتهي أبكر بنفس التكلفة.'
        : 'Suggested: ${planTitle(r.option(r.recommendedId!)!, lang)} — it finishes earliest at the same cost.');
  }
  if (g.targetSocPct != null) lines.add(socCaveat(lang));
  lines.add(tariffCaveat(lang));
  lines.add(assumptionsLine(r, lang));
  lines.add(_ar(lang)
      ? 'اختر خطة ثم راجعها ووافق عليها بالزر — التنفيذ في المحاكي فقط.'
      : 'Pick a plan, then review and approve it with the button — it runs in the Simulator only.');
  return lines.join('\n');
}

/// `explain` intent: deterministic explanations of a topic.
String explainTopic(ExplainTopic? topic, PlanResult? r, String lang) {
  switch (topic) {
    case ExplainTopic.cost:
      return r == null
          ? tariffCaveat(lang)
          : '${tariffCaveat(lang)}\n${_ar(lang) ? 'التكلفة = فاتورة الشهر مع الجلسة − بدونها.' : 'Cost = monthly bill with the session − bill without it.'}'
              '${r.notes.where((n) => n.kind == PlanNoteKind.tierCrossing || n.kind == PlanNoteKind.costDiffersNewMonth).map((n) => '\n${_note(n, r, lang)}').join()}';
    case ExplainTopic.infeasibility:
      if (r == null || r.targetFeasible) {
        return _ar(lang) ? 'لا توجد خطة غير ممكنة لشرحها الآن.' : 'There is no infeasible plan to explain right now.';
      }
      final o = r.primary!;
      return _ar(lang)
          ? 'بضبط ${_n(o.chargerSettingA, 0)} أمبير تكون القدرة ${_n(o.powerW / 1000, 2)} ك.و، فالـ ${_n(r.requiredAcWh / 1000)} ك.و.س تحتاج ${duration(o.duration, lang)}${o.pauseCount > 0 ? ' + ${duration(o.expectedPause, lang)} إيقاف' : ''} وتنتهي ${when(o.completionWithPauses, r.context.now, lang)}، بعد الموعد ${when(r.deadline!, r.context.now, lang)}.'
          : 'At ${_n(o.chargerSettingA, 0)} A the power is ${_n(o.powerW / 1000, 2)} kW, so ${_n(r.requiredAcWh / 1000)} kWh takes ${duration(o.duration, lang)}${o.pauseCount > 0 ? ' + ${duration(o.expectedPause, lang)} of pauses' : ''} and ends ${when(o.completionWithPauses, r.context.now, lang)}, after the deadline ${when(r.deadline!, r.context.now, lang)}.';
    case ExplainTopic.event:
      return _ar(lang)
          ? 'الأحداث المتاحة في المحاكي: ${SimEventRequest.values.map((e) => e.labelAr).join('، ')}. كل حدث يعيد تشغيل جلسة افتراضية ويقارنها بتوقع التوأم الرقمي.'
          : 'Simulator events available: ${SimEventRequest.values.map((e) => e.labelEn).join(', ')}. Each restarts a virtual session and compares it with the Digital Twin prediction.';
    case ExplainTopic.assumptions:
      return r == null
          ? (_ar(lang) ? 'كفاءة 90% ومعامل قدرة 0.98 وجهد 230 فولت افتراضيًا، قابلة للتعديل.' : 'Defaults: 90 % efficiency, power factor 0.98, 230 V nominal — all configurable.')
          : '${assumptionsLine(r, lang)}\n${socCaveat(lang)}';
    case ExplainTopic.plan:
    case null:
      return r == null
          ? (_ar(lang)
              ? 'أخبرني بهدفك (مثلًا: من 40% إلى 80% لبطارية 60 ك.و.س قبل 7 صباحًا) وسأحسب الخطة بالتوأم الرقمي.'
              : 'Tell me your goal (e.g. 40 % → 80 % of a 60 kWh battery by 7 AM) and the Digital Twin will compute the plan.')
          : planExplanation(r, AssistantIntentKind.setGoal, lang);
  }
}

String eventProposal(SimEventRequest e, String lang) {
  final what = switch (e) {
    SimEventRequest.telemetryLoss => _ar(lang) ? 'انقطاع الاتصال 5 دقائق بعد 10 دقائق من البدء.' : 'link lost for 5 min after 10 min.',
    SimEventRequest.staleData => _ar(lang) ? 'بيانات متوقفة 3 دقائق بعد 10 دقائق.' : 'telemetry frozen for 3 min after 10 min.',
    SimEventRequest.housePeakLoad => _ar(lang) ? 'ذروة حمل المنزل تُوقف الشحن عبر إدارة الأحمال.' : 'a house load peak makes load management pause charging.',
    SimEventRequest.lowVoltage => _ar(lang) ? 'جهد مسائي منخفض (~195 فولت).' : 'low evening voltage (~195 V).',
    SimEventRequest.noisySensors => _ar(lang) ? 'تشويش 3% وانحراف 2%/ساعة في الحساسات.' : '3 % sensor noise and 2 %/h drift.',
  };
  return _ar(lang)
      ? 'محاكاة "${e.labelAr}": $what يبدأ جلسة افتراضية جديدة. اضغط الزر للتشغيل في المحاكي.'
      : 'Simulate "${e.labelEn}": $what It starts a new virtual session. Press the button to run it in the Simulator.';
}
