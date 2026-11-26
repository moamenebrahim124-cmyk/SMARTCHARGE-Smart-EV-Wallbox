// Guided demo tour (Demo Mode, 2026-11-18): a scripted, step-by-step
// walkthrough for the supervisor demo. Arabic by default, English selectable.
// Works fully offline: the virtual wallbox, the Twin run and the Offline AI
// are all on the phone (Gemini is used only when it answers within 8 s).
//
// Isolation: receives only the virtual wallbox control and the Twin run
// controller (origin SIM). It never reaches the real ESP32.

import 'package:flutter/foundation.dart';

import '../ai/ai_answer.dart';
import '../ai/offline_ai.dart';
import '../ai/smartcharge_ai.dart';
import '../models/tariff.dart';
import '../simulator/sim_config.dart';
import '../simulator/virtual_wallbox_service.dart';
import '../state/local_planner.dart';
import '../twin/twin_run.dart';

enum TourStep { dashboard, rfid, goal, plan, run, fault, safetyStop, summary, limits }

class TourCaption {
  const TourCaption(this.titleAr, this.titleEn, this.ar, this.en);
  final String titleAr;
  final String titleEn;
  final String ar;
  final String en;
}

const tourCaptions = <TourStep, TourCaption>{
  TourStep.dashboard: TourCaption('لوحة التحكم (محاكاة)', 'Live dashboard (simulated)',
      'هذا هو الجهاز الافتراضي: نفس منطق الـ firmware، يعطي جهدًا وتيارًا وقدرة كل نصف ثانية. كل القيم مُعلَّمة SIMULATED، ولا يوجد أي تحكم في عتاد حقيقي.',
      'This is the virtual wallbox: the same logic as the firmware, reporting voltage, current and power twice a second. Every value is labelled SIMULATED and no real hardware is controlled.'),
  TourStep.rfid: TourCaption('تفويض RFID (افتراضي)', 'RFID authorization (virtual)',
      'نمرّر كارت RFID افتراضيًا. الشحن الحقيقي لا يبدأ أبدًا بدون كارت مسجّل — هنا التفويض محاكاة فقط.',
      'We tap a virtual RFID card. Real charging never starts without an enrolled card — here the authorization is simulated.'),
  TourStep.goal: TourCaption('هدف بالكلام', 'Goal in plain words',
      'المستخدم يكتب: «عايز العربية تكون جاهزة الساعة 7 الصبح». الذكاء الاصطناعي يفهم الميعاد، ويسأل عن الناقص (النسبة الحالية والمطلوبة والسعة).',
      'The user writes: “I want the car ready at 7 in the morning” (Egyptian Arabic). The AI extracts the time and asks for what is missing (current and target %, capacity).'),
  TourStep.plan: TourCaption('الخطة + شرح الذكاء الاصطناعي', 'Plan + AI explanation',
      'التوأم الرقمي يحسب الطاقة والمدة والتكلفة بالتعريفة المصرية والجدوى، والذكاء الاصطناعي يشرح الأرقام خطوة بخطوة دون أن يغيّرها.',
      'The Digital Twin computes energy, duration, Egyptian-tariff cost and feasibility; the AI explains the numbers step by step without changing them.'),
  TourStep.run: TourCaption('تشغيل بسرعة 600×', 'Run at 600×',
      'نشغّل الخطة على الجهاز الافتراضي بسرعة 600×: ليلة كاملة في أقل من دقيقة. القدرة والطاقة والتكلفة ونسبة البطارية التقديرية تتحرك مباشرة.',
      'We run the plan on the virtual wallbox at 600×: a whole night in under a minute. Power, energy, cost and the estimated battery % update live.'),
  TourStep.fault: TourCaption('حقن عطل → تنبيه Edge-AI', 'Inject a fault → Edge-AI alert',
      'نحقن زحف تيار (24 أمبير). كاشف Edge-AI يصنّفه، والذكاء الاصطناعي يشرح ما يحدث ولماذا.',
      'We inject overcurrent creep (24 A). The Edge-AI detector classifies it and the AI explains what is happening and why.'),
  TourStep.safetyStop: TourCaption('إيقاف الأمان', 'Safety stop',
      'منطق الأمان في الـ firmware يفتح الكونتاكتور فورًا ويسجّل العطل. الذكاء الاصطناعي لا يتحكم في الأمان — الحماية مستقلة.',
      'The firmware safety logic opens the contactor at once and latches the fault. The AI does not control safety — protection is independent.'),
  TourStep.summary: TourCaption('ملخص الجلسة + شريحة 650', 'Session summary + 650 kWh cliff',
      'ملخص الجلسة المحاكاة: الطاقة والمدة والتكلفة التقريبية. وتحذير شريحة 650 ك.و.س: عبورها يعيد تسعير الشهر كله.',
      'The simulated session summary: energy, duration, approximate cost — and the 650 kWh cliff: crossing it re-prices the whole month.'),
  TourStep.limits: TourCaption('ما لا يستطيع النظام فعله', 'What the system cannot do',
      'بأمانة: النظام لا يبدأ الشحن بدون كارت، ولا يتحكم في أطراف ESP32، ولا يغيّر تيار الشاحن، ولا يقرأ نسبة البطارية الحقيقية.',
      'Honestly: the system cannot start charging without a card, cannot control the ESP32 pins, cannot change the charger current and cannot read the real battery %.'),
};

/// The tour's fixed demo goal (user-entered values, labelled as such).
const tourGoalText = 'عايز العربية تكون جاهزة الساعة 7 الصبح';
const tourGoalEn = 'I want the car ready at 7 in the morning';

class DemoTour extends ChangeNotifier {
  DemoTour({
    required this.control,
    required this.run,
    required this.ai,
    this.tariff = ElectricityTariff.egyptCurrentApprox,
    this.monthToDateKwh = 560,
    this.lang = 'ar',
    DateTime Function()? clock,
  }) : _clock = clock ?? _eveningToday;

  /// The tour runs on a SIMULATED evening clock (21:00 today) so the scripted
  /// "ready by 7 AM" plan behaves the same whatever time the demo is given.
  static DateTime _eveningToday() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day, 21);
  }

  /// Simulated "now" of the tour (shown on screen).
  DateTime get simulatedNow => _clock();

  final VirtualWallboxControl? Function() control;
  final TwinRunController run;
  final SmartChargeAi ai;
  final ElectricityTariff tariff;

  /// Month-to-date kWh for the demo (close to 650 so the cliff card is meaningful).
  final double monthToDateKwh;
  final DateTime Function() _clock;
  String lang;

  int index = 0;
  TourStep get step => TourStep.values[index];
  bool get first => index == 0;
  bool get last => index == TourStep.values.length - 1;
  bool get available => control() != null;

  /// Step outputs.
  Map<String, dynamic> goal = const {};
  Map<String, dynamic>? plannerResponse;
  AiAnswer? planExplanation;
  AiAnswer? limitsAnswer;
  bool working = false;

  TourCaption get caption => tourCaptions[step]!;
  String get title => lang == 'ar' ? caption.titleAr : caption.titleEn;
  String get text => lang == 'ar' ? caption.ar : caption.en;

  void setLang(String l) {
    lang = l;
    run.lang = l;
    goal = goal.isEmpty ? goal : {...goal, 'language': l};
    notifyListeners();
    // Texts produced by this step are regenerated in the new language.
    if (step == TourStep.plan || step == TourStep.limits) _enter();
  }

  Future<void> start() => _enter();

  Future<void> next() async {
    if (last) return;
    index++;
    await _enter();
  }

  Future<void> back() async {
    if (first) return;
    index--;
    await _enter();
  }

  Future<void> goTo(TourStep s) async {
    index = s.index;
    await _enter();
  }

  RunPlan get demoPlan => RunPlan(
        capacityKwh: 40,
        startSocPct: 30,
        targetSocPct: 80,
        chargerSettingA: 16,
        start: _clock(),
        monthToDateKwh: monthToDateKwh,
        tariff: tariff,
        label: lang == 'ar' ? 'جاهزة 7 الصبح' : 'Ready by 7 am',
      );

  Future<void> _enter() async {
    final c = control();
    working = true;
    notifyListeners();
    run.lang = lang;
    switch (step) {
      case TourStep.dashboard:
        if (c != null) {
          run.reset();
          c.applyPreset(SimPreset.normal16);
          c.setSpeed(60);
        }
      case TourStep.rfid:
        if (c != null) {
          run.reset();
          c.reset();
          c.presentVirtualCard(valid: true);
        }
      case TourStep.goal:
        final now = _clock();
        goal = mergeMessage(const {}, tourGoalText, now);
        // The presenter answers the follow-up questions (user-entered values).
        goal = {...goal, 'currentSocPct': 30.0, 'targetSocPct': 80.0, 'batteryCapacityKwh': 40.0, 'chargerSettingA': 16.0, 'language': lang};
      case TourStep.plan:
        if (goal.isEmpty) goal = {...mergeMessage(const {}, tourGoalText, _clock()), 'currentSocPct': 30.0, 'targetSocPct': 80.0, 'batteryCapacityKwh': 40.0};
        goal = {...goal, 'language': lang};
        final j = localPlannerResponse(
          goal,
          LocalPlannerContext(now: _clock(), tariff: tariff, monthToDateKwh: monthToDateKwh, lang: lang, time: _fmt),
        );
        plannerResponse = j;
        final offlineText = (j['explanation'] as Map?)?['text'] as String? ?? '';
        planExplanation = await ai.explain(
          prompt: 'Explain this SIMULATED charging plan to the owner in under 120 words, step by step (energy, duration, cost, '
              'feasibility, recommendation). The numbers are computed; do not change them and do not request actions.\n$offlineText',
          offlineAnswer: () => offlineText,
          lang: lang,
        );
      case TourStep.run:
        if (!run.active) {
          run.prepare(demoPlan);
          await run.start(demoPlan, speed: 600);
        } else {
          run.setSpeed(600);
        }
      case TourStep.fault:
        if (!run.active && run.phase != RunPhase.fault) await run.start(demoPlan, speed: 60);
        if (run.phase != RunPhase.fault) {
          run.setSpeed(60);
          run.inject(RunEvent.overcurrentCreep);
        }
      case TourStep.safetyStop:
        if (run.phase != RunPhase.fault && run.active) run.inject(RunEvent.overcurrentCreep);
      case TourStep.summary:
        if (run.active) await run.stop();
      case TourStep.limits:
        limitsAnswer = AiAnswer(const OfflineSmartChargeAi().cannotDo(lang), AiSource.offline, lang: lang, fallbackReason: 'FIXED_FACTS');
    }
    working = false;
    notifyListeners();
  }

  static String _fmt(double ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms.round());
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
}
