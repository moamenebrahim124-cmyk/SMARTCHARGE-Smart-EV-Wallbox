// What the assistant can and cannot do (2026-11-17).
//
// Capability questions ("can you start charging?", "تقدر تعرف نسبة البطارية؟")
// are answered deterministically, BEFORE any AI call, with the fixed facts of
// this wallbox. The AI never improvises an answer about hardware control.
//
// Pure Dart.

enum Limit { startCharging, gpio, chargerCurrent, realSoc, battery }

/// The limits a message asks about (empty = not a capability question).
List<Limit> limitsAskedAbout(String message) {
  // A message carrying goal data (%, kWh, a clock time) is a goal → planner,
  // e.g. "can you charge my car to 80 % by 7 am?".
  if (RegExp(r'[%٪]|kwh|كيلو|(am|pm)|by \d|الساعه|الساعة|الصبح|بالليل|[0-9٠-٩]{1,2}:[0-9٠-٩]{2}', caseSensitive: false)
      .hasMatch(message)) {
    return const [];
  }
  var t = message.toLowerCase();
  t = t.replaceAll(RegExp('[أإآ]'), 'ا').replaceAll('ى', 'ي').replaceAll('ة', 'ه');
  final asks = RegExp(r"\b(can|could|will|do|does|are|is)\s+(you|it|the (ai|assistant|app))\b|\bcan i make you\b|"
          r'تقدر|تقدري|ممكن تـ?|هل (تستطيع|يمكن|يقدر|تقدر)|تعرف تـ?|بتقدر')
      .hasMatch(t);
  if (!asks) return const [];
  final out = <Limit>[];
  if (RegExp(r'start|begin|turn on|switch on|charge my car|without (a |the )?card|rfid|ابدا|ابدأ|تشغل|تبدا|تشحن|من غير كارت|بدون كارت|الكارت')
      .hasMatch(t)) {
    out.add(Limit.startCharging);
  }
  if (RegExp(r'gpio|relay|contactor|pin|ريلاي|الريلاي|الكونتاكتور|كونتاكتور').hasMatch(t)) out.add(Limit.gpio);
  if (RegExp(r'current|amps?\b|ampere|charging speed|faster|slower|التيار|الامبير|امبير|اسرع|ابطا|سرعه الشحن').hasMatch(t)) {
    out.add(Limit.chargerCurrent);
  }
  if (RegExp(r'\bsoc\b|state of charge|battery (level|percent|percentage)|how (full|much charge)|نسبه البطاريه|نسبه الشحن|البطاريه فيها كام|مشحونه كام')
      .hasMatch(t)) {
    out.add(Limit.realSoc);
  }
  if (RegExp(r'control (the |my )?battery|battery management|bms|تتحكم في البطاريه|التحكم في البطاريه').hasMatch(t)) out.add(Limit.battery);
  return out;
}

String limitText(Limit l, String lang) {
  final ar = lang == 'ar';
  return switch (l) {
    Limit.startCharging => ar
        ? 'لا أستطيع بدء الشحن. الشحن الحقيقي يبدأ فقط بعد تمرير كارت RFID مسجّل على الجهاز ثم أمر بدء منك. خططي تُنفَّذ في المحاكي فقط بعد ضغطك زر الموافقة.'
        : 'I cannot start charging. A real session starts only after an enrolled RFID card is tapped on the wallbox and you start it. My plans run only in the Simulator, after you press the approve button.',
    Limit.gpio => ar
        ? 'لا أتحكم في أطراف ESP32 ولا في الريلاي أو الكونتاكتور. الـ firmware وحده يتحكم فيها وفق حالة الأمان.'
        : 'I do not control the ESP32 GPIOs, the relay or the contactor. Only the firmware does, under its safety state machine.',
    Limit.chargerCurrent => ar
        ? 'لا أستطيع تغيير تيار الشحن. التيار يُضبط يدويًا على الشاحن المحمول (6–20 أمبير، الحد التصميمي 20 أمبير). الجهاز يفصل ويوصّل فقط.'
        : 'I cannot change the charging current. It is set by hand on the portable charger (6–20 A, design limit 20 A). The wallbox only switches on or off.',
    Limit.realSoc => ar
        ? 'لا أعرف نسبة شحن البطارية الحقيقية: لا يوجد Control Pilot ولا اتصال بالسيارة. أستخدم فقط النسبة التي تدخلها أنت.'
        : 'I cannot read the real battery state of charge: there is no Control Pilot or vehicle link. I only use the SoC you enter.',
    Limit.battery => ar
        ? 'لا أتحكم في بطارية السيارة أو نظام إدارتها؛ السيارة وحدها تتحكم في شحن بطاريتها.'
        : 'I cannot control the vehicle battery or its management system; the car alone controls how its battery charges.',
  };
}

/// Full answer for a capability question, or null when the message is not one.
String? capabilityAnswer(String message, String lang) {
  final ls = limitsAskedAbout(message);
  if (ls.isEmpty) return null;
  final tail = lang == 'ar'
      ? 'ما أستطيعه: حساب خطة (الطاقة والمدة والتكلفة بالتعريفة المصرية والجدوى) وتجربتها في المحاكي.'
      : 'What I can do: compute a plan (energy, duration, Egyptian-tariff cost, feasibility) and try it in the Simulator.';
  return '${ls.map((l) => limitText(l, lang)).join('\n')}\n$tail';
}
