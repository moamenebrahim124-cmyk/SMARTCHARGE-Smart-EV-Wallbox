// Offline SmartCharge AI (Demo Mode, 2026-11-18).
//
// The on-device fallback used whenever Gemini is not configured, times out or
// the phone is offline. It is NOT a language model: it recognises the topics a
// SmartCharge user asks about (Egyptian Arabic, Arabic, English) and builds a
// structured answer from the app's own computed data — plan fields, scenario
// results, telemetry, tariff, Edge-AI class — with fixed templates and a little
// deterministic variation. Every number it prints comes from its inputs.
//
// It never executes anything and has no path to a wallbox or command API.
//
// Pure Dart.

import 'dart:math' as math;

import '../assistant/capability_limits.dart';
import '../edge_ai/anomaly_status.dart';
import '../egypt/cliff.dart';
import '../models/fault_code.dart';
import '../models/tariff.dart';
import '../twin/scenario.dart';
import '../twin/twin_engine.dart';

/// What the offline engine may use to ground an answer (all optional).
class AiFacts {
  const AiFacts({
    this.tariff = ElectricityTariff.egyptCurrentApprox,
    this.monthToDateKwh,
    this.voltageV,
    this.currentA,
    this.powerW,
    this.state,
    this.faults = const [],
    this.anomaly,
    this.sessionKwh,
    this.sessionCostEgp,
    this.chargerSettingA = 16,
    this.capacityKwh,
    this.startSocPct,
    this.targetSocPct,
    this.simulated = true,
  });

  final ElectricityTariff tariff;

  /// Household + EV kWh this billing month (estimate in Simulation).
  final double? monthToDateKwh;
  final double? voltageV;
  final double? currentA;
  final double? powerW;

  /// Charging state name, e.g. "charging", "paused", "fault".
  final String? state;
  final List<FaultCode> faults;
  final AnomalyClass? anomaly;
  final double? sessionKwh;
  final double? sessionCostEgp;
  final double chargerSettingA;
  final double? capacityKwh;
  final double? startSocPct;
  final double? targetSocPct;
  final bool simulated;
}

enum AiTopic {
  capability,
  cannotDo,
  cliff,
  whatIf,
  cheapest,
  fastest,
  cost,
  tariff,
  fault,
  edgeAi,
  sensor,
  why,
  status,
  greeting,
  help,
  unknown,
}

class OfflineReply {
  const OfflineReply(this.text, this.topic, this.lang);
  final String text;
  final AiTopic topic;
  final String lang;
}

/// Facts of a finished or running simulated session (for [OfflineSmartChargeAi.explainRun]).
class RunFacts {
  const RunFacts({
    required this.energyKwh,
    required this.duration,
    required this.costEgp,
    this.startSocPct,
    this.endSocPct,
    this.targetSocPct,
    this.faults = const [],
    this.pauses = 0,
    this.completed = true,
    this.monthToDateKwh,
  });
  final double energyKwh;
  final Duration duration;
  final double costEgp;
  final double? startSocPct;
  final double? endSocPct;
  final double? targetSocPct;
  final List<FaultCode> faults;
  final int pauses;
  final bool completed;
  final double? monthToDateKwh;
}

class OfflineSmartChargeAi {
  const OfflineSmartChargeAi();

  static const nominalV = 230.0;

  static String detectLanguage(String s) => RegExp(r'[؀-ۿ]').hasMatch(s) ? 'ar' : 'en';

  static String normalise(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[أإآ]'), 'ا')
      .replaceAll('ى', 'ي')
      .replaceAll('ة', 'ه')
      .replaceAllMapped(RegExp('[٠-٩]'), (d) => '${d.group(0)!.codeUnitAt(0) - 0x0660}');

  /// Deterministic variation: same question → same wording (stable tests).
  static String _pick(String seed, List<String> options) {
    var h = 0;
    for (final c in seed.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return options[h % options.length];
  }

  // ───────────────────────── topics ─────────────────────────

  static bool _has(String t, String pattern) => RegExp(pattern, caseSensitive: false).hasMatch(t);

  static AiTopic topicOf(String message) {
    final t = normalise(message);
    if (limitsAskedAbout(message).isNotEmpty) return AiTopic.capability;
    if (_has(t, r"(can'?t|cannot|can not|unable to) do|limitations?|what (you|it) can'?t|can (the system|it|you) not|(system|app|wallbox) (can'?t|cannot)|not able to|مايقدرش|ميقدرش|مش بيقدر|لا يستطيع|ماتقدرش|مش هتقدر|ما لا تستطيع|لا تستطيع|مش تقدر|مش بتقدر|حدود|حاجات مش")) {
      return AiTopic.cannotDo;
    }
    if (_has(t, r'650|cliff|bracket|tier|segment|شريحه|الشريحه|شرائح|الشرايح|شريحة')) return AiTopic.cliff;
    if (_has(t, r'what if|what happens if|if i (charge|use|set|change)|ماذا لو|ايه اللي يحصل لو|لو (شحنت|غيرت|خليت|استخدمت|حطيت|ضبطت)')) return AiTopic.whatIf;
    if (_has(t, r'cheap|cheapest|save money|lowest cost|ارخص|اوفر|توفير|اقل تكلفه|اقل سعر')) return AiTopic.cheapest;
    if (_has(t, r'fastest|quickest|as soon as|asap|fast|اسرع|بسرعه|في اقل وقت')) return AiTopic.fastest;
    if (_has(t, r'cost|how much|egp|pound|bill|price of (the )?session|تكلفه|هيكلف|بكام|فلوس|جنيه|الفاتوره|تمن')) return AiTopic.cost;
    if (_has(t, r'tariff|rate|price|per kwh|تعريفه|سعر|الكيلو')) return AiTopic.tariff;
    if (_has(t, r'fault|error|welded|overcurrent|trip|stopped|safety stop|عطل|خطا|مشكله|ملحوم|وقف|فصل|حمايه')) return AiTopic.fault;
    if (_has(t, r'anomal|edge.?ai|detector|alert|warning|شذوذ|انذار|تنبيه|تحذير|الذكاء الاصطناعي على الجهاز')) return AiTopic.edgeAi;
    if (_has(t, r'sensor|voltage|current reading|zmpt|\bct\b|حساس|سينسور|الجهد|فولت|قراءه')) return AiTopic.sensor;
    if (_has(t, r'\bwhy\b|how come|explain|ليه|لماذا|اشرح|فسر|ازاي')) return AiTopic.why;
    if (_has(t, r'status|right now|current state|what is happening|الحاله|دلوقتي|بيحصل ايه|الوضع')) return AiTopic.status;
    if (_has(t, r'^(hi|hello|hey|good (morning|evening))\b|اهلا|السلام|مرحبا|صباح|مساء')) return AiTopic.greeting;
    if (_has(t, r'help|what can you|how do i|ساعدني|مساعده|تقدر تعمل ايه|بتعمل ايه|تعمل ايه')) return AiTopic.help;
    return AiTopic.unknown;
  }

  /// Extracts an ampere value ("20 A", "20 أمبير") from a what-if question.
  static double? _amps(String message) {
    final m = RegExp(r'(\d{1,2}(?:\.\d)?)\s*(a\b|amp|amps|ampere|امبير|أمبير)', caseSensitive: false).firstMatch(normalise(message));
    return m == null ? null : double.parse(m.group(1)!);
  }

  // ───────────────────────── Q&A ─────────────────────────

  OfflineReply answer(String message, AiFacts f, {String? lang}) {
    final l = lang ?? detectLanguage(message);
    final ar = l == 'ar';
    final topic = topicOf(message);
    final seed = normalise(message);
    String t;
    switch (topic) {
      case AiTopic.capability:
        t = capabilityAnswer(message, l) ?? cannotDo(l);
      case AiTopic.cannotDo:
        t = cannotDo(l);
      case AiTopic.cliff:
        t = _cliff(f, l);
      case AiTopic.whatIf:
        t = _whatIf(message, f, l);
      case AiTopic.cheapest:
        t = _cheapest(f, l);
      case AiTopic.fastest:
        t = _fastest(f, l);
      case AiTopic.cost:
        t = _cost(f, l);
      case AiTopic.tariff:
        t = _tariff(f, l);
      case AiTopic.fault:
        t = f.faults.isEmpty
            ? (ar
                ? 'لا يوجد عطل نشط الآن. أي عطل (تيار زائد، كونتاكتور ملحوم، حساس مفصول) يوقف الشحن فورًا من الـ firmware، ثم أشرح لك السبب هنا.'
                : 'No fault is active right now. Any fault (overcurrent, welded contactor, disconnected sensor) stops charging in the firmware immediately; I then explain the cause here.')
            : f.faults.map((x) => explainFault(x, l)).join('\n\n');
      case AiTopic.edgeAi:
        t = explainAnomaly(f.anomaly ?? AnomalyClass.normal, lang: l, simulated: f.simulated);
      case AiTopic.sensor:
        t = _sensor(f, l);
      case AiTopic.why:
        t = _why(f, l);
      case AiTopic.status:
        t = _status(f, l);
      case AiTopic.greeting:
        t = _pick(seed, ar
                ? ['أهلًا! أنا مساعد SmartCharge. ', 'أهلًا بيك! ']
                : ['Hi! I am the SmartCharge assistant. ', 'Hello! ']) +
            help(l);
      case AiTopic.help:
        t = help(l);
      case AiTopic.unknown:
        t = ar
            ? 'لم أفهم السؤال بالكامل. أقدر أساعدك في: خطة شحن ("عايز 80% الساعة 7 الصبح")، التكلفة والتعريفة، شريحة 650 ك.و.س، الأعطال وتنبيهات Edge-AI، وما لا يستطيع النظام فعله.'
            : 'I did not fully understand that. I can help with: a charging plan ("80 % by 7 am"), cost and tariff, the 650 kWh cliff, faults and Edge-AI alerts, and what the system cannot do.';
    }
    return OfflineReply(t, topic, l);
  }

  String help(String l) => l == 'ar'
      ? 'أقدر: أفهم هدف الشحن (النسبة الحالية والمطلوبة، السعة، ميعاد الجاهزية)، أحسب الطاقة والمدة والتكلفة بالتعريفة المصرية، أنبهك لشريحة 650 ك.و.س، أشرح الأعطال وتنبيهات Edge-AI، وأشغّل الخطة في المحاكي بعد موافقتك.'
      : 'I can: understand a charging goal (current and target %, capacity, ready-by time), compute energy, duration and Egyptian-tariff cost, warn about the 650 kWh cliff, explain faults and Edge-AI alerts, and run the plan in the Simulator after you approve it.';

  String cannotDo(String l) => [
        for (final x in Limit.values) '• ${limitText(x, l)}',
      ].join('\n');

  String _cliff(AiFacts f, String l) {
    final ar = l == 'ar';
    final h = f.monthToDateKwh;
    final rLow = f.tariff.marginalRate(600);
    final rHigh = f.tariff.marginalRate(700);
    final base = ar
        ? 'التعريفة المنزلية في مصر بالشرائح: لو تخطّى استهلاك الشهر 650 ك.و.س يُحاسَب الشهر كله بسعر الشريحة الأعلى (${_n(rHigh, 2)} بدل ${_n(rLow, 2)} جنيه/ك.و.س تقريبًا)، فجلسة صغيرة قد ترفع الفاتورة كثيرًا.'
        : 'Egyptian household billing is by segment: if the month passes 650 kWh, the WHOLE month is billed at the higher price (≈ ${_n(rHigh, 2)} instead of ≈ ${_n(rLow, 2)} EGP/kWh), so one small session can raise the bill a lot.';
    if (h == null) return base;
    final next = f.tariff.nextThreshold(h);
    final left = next == null ? null : next - h;
    final extra = left == null
        ? ''
        : (ar
            ? '\nاستهلاك الشهر حتى الآن ≈ ${_n(h)} ك.و.س؛ متبقي ≈ ${_n(left)} ك.و.س قبل الشريحة التالية (${_n(next!)} ك.و.س).'
            : '\nThis month so far ≈ ${_n(h)} kWh; ≈ ${_n(left)} kWh left before the next segment (${_n(next!)} kWh).');
    final s = f.sessionKwh;
    if (s != null && s > 0) {
      final c = CliffAnalysis.of(f.tariff, monthToDateKwh: h, sessionKwh: s);
      if (c.isCliff) {
        return '$base$extra\n${ar ? 'هذه الجلسة (${_n(s, 1)} ك.و.س) تعبر الشريحة: تكلفتها الفعلية ≈ ${_n(c.sessionCostEgp)} جنيه بدل ≈ ${_n(c.atCurrentRateEgp)} جنيه.' : 'This session (${_n(s, 1)} kWh) crosses a segment: its real cost is ≈ ${_n(c.sessionCostEgp)} EGP instead of ≈ ${_n(c.atCurrentRateEgp)} EGP.'}';
      }
    }
    return '$base$extra';
  }

  String _whatIf(String message, AiFacts f, String l) {
    final ar = l == 'ar';
    final a = _amps(message) ?? (f.chargerSettingA == 20 ? 16.0 : 20.0);
    final cap = f.capacityKwh ?? 40;
    final s = f.startSocPct ?? 50;
    final tg = f.targetSocPct ?? 80;
    final v = f.voltageV ?? nominalV;
    final wallKwh = cap * (tg - s) / 100 / 0.9;
    double hours(double amps) => wallKwh / (v * amps / 1000);
    final base = f.chargerSettingA;
    final hNew = hours(a);
    final hOld = hours(base);
    final diffMin = ((hOld - hNew) * 60).round();
    if (a > 20) {
      return ar
          ? 'الحد التصميمي للجهاز 20 أمبير؛ ${_n(a)} أمبير سيفصل الحماية (تيار زائد). التيار يُضبط يدويًا على الشاحن المحمول.'
          : 'The design limit is 20 A; ${_n(a)} A would trip the overcurrent protection. Current is set by hand on the portable charger.';
    }
    return ar
        ? 'لو الشاحن على ${_n(a)} أمبير بدل ${_n(base)}: القدرة ≈ ${_n(v * a / 1000, 1)} ك.و عند ${_n(v)} فولت، والطاقة المطلوبة (${_n(s)}% → ${_n(tg)}% من ${_n(cap)} ك.و.س) ≈ ${_n(wallKwh, 1)} ك.و.س من الحائط، فالمدة ≈ ${_dur(hNew, l)} بدل ${_dur(hOld, l)} (${diffMin >= 0 ? 'أسرع' : 'أبطأ'} بـ ${diffMin.abs()} دقيقة). التكلفة لا تتغير تقريبًا: التعريفة بالشرائح الشهرية لا بالساعة. (محاكاة)'
        : 'At ${_n(a)} A instead of ${_n(base)} A: power ≈ ${_n(v * a / 1000, 1)} kW at ${_n(v)} V; the energy needed (${_n(s)} % → ${_n(tg)} % of ${_n(cap)} kWh) is ≈ ${_n(wallKwh, 1)} kWh at the wall, so it takes ≈ ${_dur(hNew, l)} instead of ${_dur(hOld, l)} (${diffMin.abs()} min ${diffMin >= 0 ? 'faster' : 'slower'}). Cost barely changes: the tariff is by monthly segment, not by hour. (Simulated)';
  }

  String _cheapest(AiFacts f, String l) {
    final ar = l == 'ar';
    final h = f.monthToDateKwh;
    final next = h == null ? null : f.tariff.nextThreshold(h);
    final tip = (h == null || next == null)
        ? ''
        : (ar
            ? ' الأهم: متبقي ≈ ${_n(next - h)} ك.و.س قبل الشريحة التالية — اشحن أقل من ذلك هذا الشهر لو أمكن.'
            : ' What matters: ≈ ${_n(next - h)} kWh are left before the next segment — charge less than that this month if you can.');
    return ar
        ? 'الأرخص في مصر لا يعتمد على الساعة: التعريفة المنزلية بالشرائح الشهرية وليست بوقت الاستخدام، لذلك "ساعات رخيصة" غير متاحة. الشحن ليلًا مفيد للشبكة ولتجنّب تحميل البيت، لكن السعر نفسه.$tip'
        : 'The cheapest option in Egypt does not depend on the hour: household tariffs are by monthly segment, not time-of-use, so "cheap hours" do not exist. Charging at night helps the grid and avoids house overload, but the price is the same.$tip';
  }

  String _fastest(AiFacts f, String l) {
    final ar = l == 'ar';
    final v = f.voltageV ?? nominalV;
    return ar
        ? 'الأسرع: ابدأ الآن مع ضبط الشاحن المحمول على 20 أمبير (الحد التصميمي) ≈ ${_n(v * 20 / 1000, 1)} ك.و. بشرط أن يتحمل البيت: مدير الأحمال يوقف الشحن مؤقتًا لو تخطى البيت + السيارة حد العداد، والجهد تحت 195 فولت لمدة 10 ثوانٍ يوقفه أيضًا.'
        : 'Fastest: start now with the portable charger set to 20 A (the design limit) ≈ ${_n(v * 20 / 1000, 1)} kW — as long as the house allows it: the load manager pauses charging if house + car exceed the main limit, and voltage below 195 V for 10 s pauses it too.';
  }

  String _cost(AiFacts f, String l) {
    final ar = l == 'ar';
    final h = f.monthToDateKwh ?? 0;
    final rate = f.tariff.marginalRate(h);
    final s = f.sessionKwh;
    if (s != null && s > 0) {
      final c = CliffAnalysis.of(f.tariff, monthToDateKwh: h, sessionKwh: s);
      return ar
          ? 'تكلفة الجلسة ≈ ${_n(c.sessionCostEgp, 1)} جنيه لـ ${_n(s, 2)} ك.و.س (سعر الشريحة الحالي ≈ ${_n(rate, 2)} جنيه/ك.و.س)${c.isCliff ? '، وتشمل أثر عبور شريحة' : ''}. القيمة تقديرية ≈ ومحاكاة.'
          : 'This session costs ≈ ${_n(c.sessionCostEgp, 1)} EGP for ${_n(s, 2)} kWh (current segment price ≈ ${_n(rate, 2)} EGP/kWh)${c.isCliff ? ', including a segment crossing' : ''}. Approximate and simulated.';
    }
    return ar
        ? 'سعر الكيلوواط ساعة الحالي ≈ ${_n(rate, 2)} جنيه (حسب استهلاك الشهر ≈ ${_n(h)} ك.و.س). مثال: 10 ك.و.س ≈ ${_n(CliffAnalysis.of(f.tariff, monthToDateKwh: h, sessionKwh: 10).sessionCostEgp, 1)} جنيه.'
        : 'The current price is ≈ ${_n(rate, 2)} EGP/kWh (month so far ≈ ${_n(h)} kWh). Example: 10 kWh ≈ ${_n(CliffAnalysis.of(f.tariff, monthToDateKwh: h, sessionKwh: 10).sessionCostEgp, 1)} EGP.';
  }

  String _tariff(AiFacts f, String l) {
    final ar = l == 'ar';
    final lines = <String>[];
    double lo = 0;
    for (final b in f.tariff.brackets) {
      final hi = b.upToKwh;
      lines.add(hi == null
          ? (ar ? '• أكثر من ${_n(lo)}: ${_n(b.ratePerKwh, 2)}' : '• above ${_n(lo)}: ${_n(b.ratePerKwh, 2)}')
          : '• ${_n(lo)}–${_n(hi)}: ${_n(b.ratePerKwh, 2)}');
      lo = hi ?? lo;
    }
    return '${ar ? 'شرائح التعريفة المنزلية (جنيه/ك.و.س، تقريبية):' : 'Household tariff segments (EGP/kWh, approximate):'}\n${lines.join('\n')}\n'
        '${ar ? 'لا يوجد تسعير بوقت الاستخدام؛ عبور 650 ك.و.س يعيد تسعير الشهر كله.' : 'There is no time-of-use pricing; passing 650 kWh re-prices the whole month.'}';
  }

  String _sensor(AiFacts f, String l) {
    final ar = l == 'ar';
    final v = f.voltageV;
    final i = f.currentA;
    final reading = (v == null && i == null)
        ? ''
        : (ar
            ? 'القراءة الآن${f.simulated ? ' (محاكاة)' : ''}: ${v == null ? '—' : '${_n(v)} فولت'} و ${i == null ? '—' : '${_n(i, 1)} أمبير'}. '
            : 'Reading now${f.simulated ? ' (simulated)' : ''}: ${v == null ? '—' : '${_n(v)} V'}, ${i == null ? '—' : '${_n(i, 1)} A'}. ');
    return reading +
        (ar
            ? 'الجهاز يقيس الجهد بحساس ZMPT101B والتيار بمحوّل تيار (CT). كل قناة لها حالة صلاحية: لو فُصل حساس يتم إعلان القناة غير صالحة ويتوقف الشحن بأمان بدل الاعتماد على قراءة خاطئة.'
            : 'The wallbox measures voltage with a ZMPT101B and current with a CT. Each channel has its own validity: if a sensor is disconnected the channel is marked invalid and charging stops safely instead of trusting a wrong value.');
  }

  String _why(AiFacts f, String l) {
    if (f.faults.isNotEmpty) return f.faults.map((x) => explainFault(x, l)).join('\n\n');
    if (f.anomaly != null && f.anomaly != AnomalyClass.normal) return explainAnomaly(f.anomaly!, lang: l, simulated: f.simulated);
    final ar = l == 'ar';
    return switch (f.state) {
      'paused' => ar
          ? 'الشحن متوقف مؤقتًا: إما مدير الأحمال (البيت + السيارة فوق حد العداد) أو الجهد تحت 195 فولت. يستأنف تلقائيًا عند زوال السبب.'
          : 'Charging is paused: either the load manager (house + car above the main limit) or voltage below 195 V. It resumes automatically once the cause clears.',
      _ => ar
          ? 'الخطة مبنية على: الطاقة = السعة × (الهدف − البداية) ÷ الكفاءة، والمدة = الطاقة ÷ القدرة (الجهد × التيار). التكلفة من شرائح التعريفة الشهرية.'
          : 'The plan is built from: energy = capacity × (target − start) ÷ efficiency, and duration = energy ÷ power (voltage × current). Cost comes from the monthly tariff segments.',
    };
  }

  String _status(AiFacts f, String l) {
    final ar = l == 'ar';
    final st = f.state ?? (ar ? 'غير معروف' : 'unknown');
    final p = f.powerW;
    return ar
        ? 'الحالة${f.simulated ? ' (محاكاة)' : ''}: $st${p == null ? '' : '، القدرة ≈ ${_n(p / 1000, 2)} ك.و'}${f.sessionKwh == null ? '' : '، الطاقة ${_n(f.sessionKwh!, 2)} ك.و.س'}${f.sessionCostEgp == null ? '' : '، ≈ ${_n(f.sessionCostEgp!, 1)} جنيه'}.'
        : 'Status${f.simulated ? ' (simulated)' : ''}: $st${p == null ? '' : ', power ≈ ${_n(p / 1000, 2)} kW'}${f.sessionKwh == null ? '' : ', energy ${_n(f.sessionKwh!, 2)} kWh'}${f.sessionCostEgp == null ? '' : ', ≈ ${_n(f.sessionCostEgp!, 1)} EGP'}.';
  }

  // ───────────────────────── explanations ─────────────────────────

  String explainFault(FaultCode f, String l) {
    final ar = l == 'ar';
    return switch (f) {
      FaultCode.contactorWelded => ar
          ? 'كونتاكتور ملحوم: يمر تيار (> 4 أمبير لمدة 5 ثوانٍ) والكونتاكتور مأمور بالفتح. هذا عطل أمان مقفول: يجب فصل الكهرباء وفحص الكونتاكتور يدويًا، ولا يمكن مسحه عن بُعد.'
          : 'Welded contactor: current flows (> 4 A for 5 s) while the contactor is commanded OPEN. This is a latched safety fault: isolate the supply and inspect the contactor by hand; it cannot be cleared remotely.',
      FaultCode.overcurrent => ar
          ? 'تيار زائد: التيار تخطى حد الحماية (20 أمبير) فأوقف الـ firmware الشحن وفتح الكونتاكتور فورًا. تحقق من ضبط الشاحن المحمول.'
          : 'Overcurrent: the current passed the protection limit (20 A), so the firmware stopped charging and opened the contactor at once. Check the portable charger setting.',
      FaultCode.voltageSensor => ar
          ? 'حساس الجهد غير صالح (مفصول أو مشبّع): لا يمكن التحقق من الجهد، فيتوقف الشحن بأمان حتى تعود القناة سليمة.'
          : 'Voltage sensor invalid (disconnected or saturated): the voltage cannot be verified, so charging stops safely until the channel is healthy again.',
      FaultCode.currentSensor => ar
          ? 'حساس التيار غير صالح: بدون قياس تيار موثوق لا يمكن حماية الدائرة، فيتوقف الشحن.'
          : 'Current sensor invalid: without a trustworthy current reading the circuit cannot be protected, so charging stops.',
      FaultCode.contactor => ar
          ? 'عطل تغذية راجعة للكونتاكتور: حالته الفعلية لا تطابق الأمر، فيتوقف الشحن.'
          : 'Contactor feedback fault: its actual state does not match the command, so charging stops.',
      FaultCode.voltageOutOfRange => ar
          ? 'الجهد خارج المدى المسموح لفترة متواصلة: أُوقف الشحن لحماية السيارة والتركيبات.'
          : 'Voltage out of range for a sustained time: charging was stopped to protect the car and the installation.',
      FaultCode.frequencyOutOfRange => ar ? 'التردد خارج المدى المسموح: أُوقف الشحن.' : 'Frequency out of range: charging was stopped.',
      FaultCode.invalidMeasurement => ar ? 'قياس غير منطقي: أُوقف الشحن بأمان.' : 'Implausible measurement: charging was stopped safely.',
      FaultCode.rfidReader => ar ? 'قارئ RFID لا يستجيب: لا يمكن تفويض جلسة جديدة.' : 'RFID reader not responding: a new session cannot be authorised.',
    };
  }

  String explainAnomaly(AnomalyClass c, {required String lang, List<String> flags = const [], bool simulated = true}) {
    final ar = lang == 'ar';
    final tag = simulated ? (ar ? ' (محاكاة)' : ' (simulated)') : '';
    final body = switch (c) {
      AnomalyClass.normal => ar
          ? 'كاشف Edge-AI يرى سلوكًا طبيعيًا: الجهد والتيار في المدى المتوقع.'
          : 'The Edge-AI detector sees normal behaviour: voltage and current are where they should be.',
      AnomalyClass.currentFluctuation => ar
          ? 'تذبذب في التيار: التيار يتغير بسرعة أكثر من المعتاد (توصيلة سايبة أو شاحن غير مستقر). تنبيه فقط؛ الحماية في الـ firmware مستقلة.'
          : 'Current fluctuation: the current changes faster than normal (loose connection or unstable charger). Advisory only; firmware protection is independent.',
      AnomalyClass.voltageSagUnderLoad => ar
          ? 'هبوط جهد تحت الحمل: الجهد ينخفض عند السحب — شبكة ضعيفة أو كابل طويل. لو نزل تحت 195 فولت لمدة 10 ثوانٍ يتوقف الشحن مؤقتًا.'
          : 'Voltage sag under load: voltage drops while drawing current — weak grid or long cable. Below 195 V for 10 s charging pauses.',
      AnomalyClass.overcurrentCreep => ar
          ? 'زحف التيار: التيار يرتفع تدريجيًا نحو حد الحماية. لو تخطى 20 أمبير يفصل الـ firmware فورًا.'
          : 'Overcurrent creep: the current is slowly rising toward the protection limit. Past 20 A the firmware trips at once.',
      AnomalyClass.currentWhileOff => ar
          ? 'تيار والكونتاكتور مفتوح: علامة كونتاكتور ملحوم. لو استمر > 4 أمبير لمدة 5 ثوانٍ يُعلن عطل CONTACTOR_WELDED.'
          : 'Current while OFF: a sign of a welded contactor. If > 4 A lasts 5 s, a CONTACTOR_WELDED fault is raised.',
      AnomalyClass.implausibleValues => ar
          ? 'قيم غير منطقية: غالبًا حساس مفصول أو مشبّع. القناة تُعلَن غير صالحة ويتوقف الشحن.'
          : 'Implausible values: most likely a disconnected or saturated sensor. The channel is marked invalid and charging stops.',
      AnomalyClass.dropoutStale => ar
          ? 'بيانات ناقصة أو قديمة: الاتصال انقطع أو القياس توقف. التطبيق يعرضها كقديمة ولا يعتمد عليها.'
          : 'Missing or stale data: the link dropped or measurement stopped. The app marks it stale and does not rely on it.',
      AnomalyClass.overLimit => ar
          ? 'البيت + السيارة فوق حد العداد: مدير الأحمال يوقف الشحن مؤقتًا ويستأنفه عند انخفاض حمل البيت.'
          : 'House + EV over the limit: the load manager pauses charging and resumes when the house load drops.',
    };
    final f = flags.isEmpty ? '' : (ar ? '\nالقواعد المفعّلة: ${flags.join(', ')}' : '\nRules fired: ${flags.join(', ')}');
    return '${ar ? 'Edge-AI — ${c.label}$tag: ' : 'Edge-AI — ${c.label}$tag: '}$body$f';
  }

  /// Step-by-step explanation of a Twin scenario from its COMPUTED results.
  String explainScenario(ScenarioEvaluation e, ScenarioInputs s,
      {required String lang, required String Function(double ms) time, AiFacts facts = const AiFacts()}) {
    final ar = lang == 'ar';
    if (!e.ready) {
      final miss = [...e.missing, ...e.errors];
      return ar
          ? 'لا أستطيع الشرح قبل اكتمال المدخلات: ${miss.join('، ')}.'
          : 'I cannot explain it until the inputs are complete: ${miss.join(', ')}.';
    }
    final input = e.input!;
    final cmp = e.comparison!;
    final eff = s.efficiencyPct ?? assumedChargingEfficiencyPct;
    final battKwh = s.capacityKwh! * (s.targetSocPct! - s.startSocPct!) / 100;
    final wallKwh = input.targetWh / 1000;
    final kw = input.powerW / 1000;
    final amps = input.powerW / (input.voltageV ?? nominalV);
    final rec = cmp.recommended ?? TwinStrategy.now;
    final r = cmp.of(rec);
    final out = <String>[];
    String nm(TwinStrategy x) => switch (x) {
          TwinStrategy.now => ar ? 'ابدأ الآن' : 'Start now',
          TwinStrategy.window => ar ? 'نافذة زمنية' : 'Time window',
          TwinStrategy.cheapest => ar ? 'أرخص الساعات' : 'Cheapest hours',
        };

    out.add(ar
        ? '1) الطاقة: ${_n(s.capacityKwh!)} ك.و.س × (${_n(s.targetSocPct!)}% − ${_n(s.startSocPct!)}%) = ${_n(battKwh, 1)} ك.و.س للبطارية، ÷ كفاءة ${_n(eff)}% = ${_n(wallKwh, 1)} ك.و.س من الحائط.'
        : '1) Energy: ${_n(s.capacityKwh!)} kWh × (${_n(s.targetSocPct!)} % − ${_n(s.startSocPct!)} %) = ${_n(battKwh, 1)} kWh into the battery, ÷ ${_n(eff)} % efficiency = ${_n(wallKwh, 1)} kWh from the wall.');
    out.add(ar
        ? '2) القدرة: ${_n(kw, 2)} ك.و (≈ ${_n(amps, 1)} أمبير) — المصدر: ${_basis(input.powerBasis, l: lang)}.'
        : '2) Power: ${_n(kw, 2)} kW (≈ ${_n(amps, 1)} A) — source: ${_basis(input.powerBasis, l: lang)}.');
    if (r != null && r.feasible && r.startMs != null && r.completionMs != null) {
      final mins = r.chargingMinutes ?? (r.completionMs! - r.startMs!) / 60000;
      out.add(ar
          ? '3) المدة ≈ ${_dur(mins / 60, lang)}: البدء ${time(r.startMs!)} والانتهاء ${time(r.completionMs!)}.'
          : '3) Duration ≈ ${_dur(mins / 60, lang)}: start ${time(r.startMs!)}, finish ${time(r.completionMs!)}.');
      final mtd = facts.monthToDateKwh;
      if (mtd != null) {
        final c = CliffAnalysis.of(facts.tariff, monthToDateKwh: mtd, sessionKwh: wallKwh);
        out.add(ar
            ? '4) التكلفة ≈ ${_n(c.sessionCostEgp, 1)} جنيه بشرائح التعريفة (الشهر عند ≈ ${_n(mtd)} ك.و.س)${c.isCliff ? '؛ تنبيه: الجلسة تعبر شريحة وتزيد التكلفة ≈ ${_n(c.cliffExtraEgp)} جنيه' : ''}.'
            : '4) Cost ≈ ${_n(c.sessionCostEgp, 1)} EGP by tariff segment (month at ≈ ${_n(mtd)} kWh)${c.isCliff ? '; warning: the session crosses a segment, adding ≈ ${_n(c.cliffExtraEgp)} EGP' : ''}.');
      } else if (r.estimatedCost != null) {
        out.add(ar ? '4) التكلفة ≈ ${_n(r.estimatedCost!, 1)} ${r.currency ?? 'جنيه'}.' : '4) Cost ≈ ${_n(r.estimatedCost!, 1)} ${r.currency ?? 'EGP'}.');
      } else {
        out.add(ar ? '4) التكلفة: لا توجد تعريفة مضبوطة.' : '4) Cost: no tariff configured.');
      }
      final dl = input.deadlineMs;
      out.add(dl == null
          ? (ar ? '5) الجدوى: لا يوجد ميعاد مغادرة، فالخطة ممكنة.' : '5) Feasibility: no departure time, so the plan is feasible.')
          : (ar
              ? '5) الجدوى: جاهزة قبل ${time(dl.toDouble())}${r.worstCaseFeasible ? ' حتى لو انخفضت القدرة' : '، لكن لو انخفضت القدرة قد لا تكتمل'}.'
              : '5) Feasibility: ready before ${time(dl.toDouble())}${r.worstCaseFeasible ? ' even if power drops' : ', but at lower power it may not finish'}.'));
    } else if (r != null) {
      out.add(ar ? '3) الخطة غير ممكنة: ${_reason(r, lang)}' : '3) The plan is not possible: ${_reason(r, lang)}');
    }
    final cons = [...?r?.violations, ...?r?.warnings];
    if (cons.isNotEmpty) out.add(ar ? '6) القيود: ${cons.join(' ')}' : '6) Constraints: ${cons.join(' ')}');
    final alts = cmp.results.where((x) => x.strategy != rec).toList();
    if (alts.isNotEmpty) {
      out.add((ar ? '7) البدائل: ' : '7) Alternatives: ') +
          alts
              .map((x) => x.feasible && x.completionMs != null
                  ? '${nm(x.strategy)} → ${ar ? 'تنتهي' : 'done'} ${time(x.completionMs!)}'
                  : '${nm(x.strategy)} → ${_reason(x, lang)}')
              .join(ar ? '؛ ' : '; '));
    }
    final top = e.sensitivities.isEmpty ? null : e.sensitivities.first;
    out.add(ar
        ? '8) التوصية: ${nm(rec)}.${top == null ? '' : ' أكثر عامل مؤثر: ${_factor(top.factor, lang)} (${top.becomesInfeasible ? 'قد يجعل الخطة غير ممكنة' : top.deltaMinutes == null ? '—' : '${top.deltaMinutes!.round()} دقيقة'}).'} النتائج محاكاة والنسبة من إدخالك.'
        : '8) Recommendation: ${nm(rec)}.${top == null ? '' : ' Biggest factor: ${top.factor} (${top.change} → ${top.becomesInfeasible ? 'may become infeasible' : top.deltaMinutes == null ? 'n/a' : '${top.deltaMinutes!.round()} min'}).'} Results are simulated; SoC is your input.');
    // Renumber: optional steps (constraints, alternatives) may be absent.
    final num = RegExp(r'^\d\) ');
    return [for (var i = 0; i < out.length; i++) '${i + 1}) ${out[i].replaceFirst(num, '')}'].join('\n');
  }

  /// Summary of a simulated run (finished or stopped).
  String explainRun(RunFacts r, String lang) {
    final ar = lang == 'ar';
    final h = r.duration.inMinutes / 60;
    final soc = (r.startSocPct != null && r.endSocPct != null)
        ? (ar ? ' البطارية (تقديري، من نسبة البداية التي أدخلتها): ${_n(r.startSocPct!)}% → ${_n(r.endSocPct!)}%.' : ' Battery (estimated, from your entered start): ${_n(r.startSocPct!)} % → ${_n(r.endSocPct!)} %.')
        : '';
    final faults = r.faults.isEmpty ? '' : '\n${r.faults.map((x) => explainFault(x, lang)).join('\n')}';
    final pauses = r.pauses == 0 ? '' : (ar ? ' توقف مؤقت ${r.pauses} مرة.' : ' Paused ${r.pauses}×.');
    return (ar
            ? '${r.completed ? 'اكتملت' : 'توقفت'} الجلسة المحاكاة: ${_n(r.energyKwh, 2)} ك.و.س في ${_dur(h, lang)}، التكلفة ≈ ${_n(r.costEgp, 1)} جنيه.'
            : 'Simulated session ${r.completed ? 'completed' : 'stopped'}: ${_n(r.energyKwh, 2)} kWh in ${_dur(h, lang)}, cost ≈ ${_n(r.costEgp, 1)} EGP.') +
        soc +
        pauses +
        faults;
  }

  // ───────────────────────── helpers ─────────────────────────

  static String _reason(TwinResult r, String l) {
    final ar = l == 'ar';
    return switch (r.reason) {
      'NO_TIME_OF_USE_TARIFF' => ar ? 'تحتاج تعريفة بوقت الاستخدام؛ تعريفتك بالشرائح الشهرية فالساعة لا تغير السعر.' : 'needs a time-of-use tariff; yours is by monthly segment, so the hour does not change the price.',
      'NO_DEADLINE' => ar ? 'تحتاج ميعاد مغادرة.' : 'needs a departure time.',
      'NO_WINDOW' => ar ? 'تحتاج نافذة شحن.' : 'needs a charging window.',
      'TARGET_NOT_REACHED_BEFORE_DEADLINE' => ar
          ? 'لا تصل للهدف قبل الميعاد (ينقص ${_n((r.shortfallWh ?? 0) / 1000, 1)} ك.و.س).'
          : 'misses the target by ${_n((r.shortfallWh ?? 0) / 1000, 1)} kWh before the deadline.',
      'CONSTRAINT_VIOLATION' => r.violations.isNotEmpty ? r.violations.first : (ar ? 'تخالف قيدًا.' : 'violates a constraint.'),
      'DEADLINE_IN_PAST' => ar ? 'الميعاد فات.' : 'the departure time has passed.',
      _ => r.reason ?? '',
    };
  }

  static String _factor(String f, String l) => l != 'ar'
      ? f
      : switch (f) {
          'Charging power' => 'قدرة الشحن',
          'Target battery %' => 'النسبة المطلوبة',
          'Starting battery %' => 'نسبة البداية',
          'Charging efficiency' => 'كفاءة الشحن',
          _ => f,
        };

  static String _basis(String b, {required String l}) {
    final ar = l == 'ar';
    return switch (b) {
      'USER' => ar ? 'من إدخالك' : 'your input',
      'MEASURED_SIMULATED' => ar ? 'قياس محاكاة' : 'simulated measurement',
      'MEASURED_REAL' => ar ? 'قياس حقيقي' : 'real measurement',
      'HISTORY' || 'HISTORY_SIMULATED' => ar ? 'متوسط الجلسات السابقة' : 'average of past sessions',
      _ => b,
    };
  }

  static String _n(double v, [int d = 0]) {
    final f = math.pow(10, d).toDouble();
    final r = (v * f).round() / f;
    return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(d);
  }

  static String _dur(double hours, String l) {
    final total = (hours * 60).round();
    final h = total ~/ 60;
    final m = total % 60;
    if (l == 'ar') return h == 0 ? '$m دقيقة' : (m == 0 ? '$h ساعة' : '$h ساعة و $m دقيقة');
    return h == 0 ? '$m min' : (m == 0 ? '$h h' : '$h h $m min');
  }
}
