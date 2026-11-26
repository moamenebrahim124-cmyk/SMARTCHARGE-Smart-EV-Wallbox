# 25 — Demo Mode Guide / دليل وضع العرض (SmartCharge 1.7.0)

*2026-11-18. App `SmartCharge-1.7.0.apk` (version 1.7.0+9). Everything in this guide runs in **Simulation mode** — no real hardware is controlled.*

---

## English

### 1. What Demo Mode adds
| Area | What works now | Where |
|---|---|---|
| **AI with automatic fallback** | One AI layer for the Assistant, Twin explanations, missions, Edge-AI alerts and run summaries: **Gemini** (backend agent, ≤ 8 s) → otherwise the on-device **Offline AI**. Every answer shows a badge: **Gemini** or **Offline AI**. Never a raw error. | `lib/ai/` |
| **Offline AI** | Understands Egyptian Arabic / Arabic / English questions (ready-by, target %, capacity, cheapest, fastest, why, what-if, cost, tariff, 650 kWh cliff, faults, sensors, Edge-AI, capabilities). Answers are built from the app's computed numbers (deterministic templates). Refuses correctly: no start without RFID, no GPIO/relay control, no charger-current change, no real SoC. | `lib/ai/offline_ai.dart` |
| **Twin → Live** (new first tab) | 2.5D scene (EV + wallbox + cable), editable plan chips (now %, target %, capacity, ready-by, 16/20 A), plan card, **Run in Simulation**: virtual RFID → contactor ON (virtual) → live kW/A/V, kWh, ≈ EGP, estimated SoC, remaining time; **1× / 10× / 60× / 600×**; timeline with a "now" marker; event injection; Edge-AI card + AI explanation; session summary + 650 kWh cliff card. | `lib/screens/twin/run_view.dart`, `lib/twin/twin_run.dart` |
| **Lab** | "Explain this scenario" always works (Gemini or Offline AI). New **Run in Simulation** button. | `lab_view.dart` |
| **Planner** | Works unpaired / offline: the goal is parsed and planned on the phone with the same Twin model ("OFFLINE AI · VALIDATED LOCALLY"). **Run in Simulation** button. Approving an offline plan creates an offline mission. | `state/local_planner.dart` |
| **Missions** | "Offline missions": create → re-simulated on the phone (*validated locally*) → **Approve & run (SIM)** → runs on the virtual wallbox → completed with a summary. "Ask the charging agent" works unpaired. | `state/local_missions.dart` |
| **Event injection** | Grid sag (≈ 192 V → pause after 10 s), voltage restore, outage / restore, overcurrent creep (24 A → trip), voltage sensor disconnected, welded contactor (→ CONTACTOR_WELDED). The virtual wallbox, its safety logic, the Edge-AI class and the AI explanation all react. | `RunEvent` |
| **Demo tour** | 9 scripted steps, Arabic by default, English selectable, Next/Back, fully offline. | Settings → *Demo tour*, or Simulator → tour icon |
| **Reduce effects** | Settings toggle: static scene + values (the OS reduce-motion setting does the same). | Settings → System |

### 2. How to run the demo
1. Install `Delivery/03_App/SmartCharge-1.7.0.apk`.
2. Settings → Connection → **Simulator**. The purple banner **SIMULATION MODE — NO REAL HARDWARE CONTROL** (with its Arabic line) stays visible on every screen.
3. *(Optional, for Gemini)* pair the app (Settings → Connection → Internet) **and** configure `GEMINI_API_KEY` on the server (§5). Without either, everything still works with the Offline AI.
4. Settings → **Demo tour** (or the tour icon on the Simulator screen). Read each caption, press **Next**.

| # | Step | What the audience sees |
|---|---|---|
| 1 | Live dashboard (simulated) | Virtual wallbox charging: state, V, A, kW, RFID, contactor — all SIMULATED |
| 2 | RFID authorize (virtual) | Virtual card accepted; nothing charges without a card |
| 3 | Goal in Egyptian Arabic | «عايز العربية تكون جاهزة الساعة 7 الصبح» → ready-by 07:00 parsed; now/target/capacity entered by the presenter (labelled *your input*) |
| 4 | Plan + AI explanation | Simulated clock 21:00: start 21:00 → done ≈ 03:02, 22.2 kWh, ≈ 48 EGP, feasible; 8-step explanation with the source badge |
| 5 | Run at 600× | Scene: energy particles, green pulsing light, battery bar rising; kWh and ≈ EGP counting |
| 6 | Inject a fault | Overcurrent creep (24 A) → Edge-AI class + AI explanation |
| 7 | Safety stop | Red alert pulse, SAFETY STOP, contactor OFF, fault listed |
| 8 | Summary + 650 kWh cliff | Energy / duration / ≈ cost, AI summary; cliff card (month ≈ 560 kWh simulated) |
| 9 | What the system cannot do | Fixed facts (never a model answer): no start without RFID, no GPIO, no current change, no real SoC, no battery control |

The tour uses a **simulated evening clock (21:00)** so the "ready by 7 AM" plan looks the same at any time of day; this is shown on screen ("Simulated clock: 21:00").

### 3. What is simulated vs real
| Simulated (always badged) | Real |
|---|---|
| Every value on the Live view, the tour, the Simulator, offline missions | Nothing in Simulation mode touches the ESP32 |
| Battery % — **estimated from the start value you enter** (the box cannot read the car) | Tariff tables (EGYPTERA schedule, approximate ≈) |
| Costs (≈), month-to-date kWh in the tour (560 kWh) | The calculation model (same Twin as the backend, golden vectors) |
| Edge-AI class during a run (mapped from the injected event, "SIM STREAM") | — |

Isolation: the live run, offline missions, tour and AI receive only the **virtual** wallbox control (origin SIM). Tests prove no import path to the ESP32 / cloud command services, the physical command gate or the DI root (`test/demo_mode_test.dart` "Isolation", plus the existing `sim_isolation_test.dart` and `assistant_isolation_test.dart`). Real mode is unchanged.

### 4. AI sources and fallback rules
* **Gemini** is used when: the app is paired, the server has `GEMINI_API_KEY`, and the reply arrives within **8 s** with non-empty text. Badge: *Gemini*.
* Otherwise the **Offline AI** answers (reason kept internally: NOT_PAIRED, NOT_CONFIGURED, TIMEOUT, OFFLINE, FAILED). Badge: *Offline AI*.
* Hardware-capability questions always get the fixed facts (Offline AI badge) — never a model answer.
* If both fail, the user sees a short helpful message; the computed numbers are never affected.
* UI: typing indicator, word-by-word reveal (instant with reduce-motion), suggestion chips, retry on notices, conversation history for the session.

### 5. Gemini key — configuration (the value is never written anywhere)
* Create the key in **Google AI Studio** (aistudio.google.com → *Get API key* → *Create API key*). Keep **billing disabled** (free tier only).
* It is stored **only** as the environment variable `GEMINI_API_KEY` on the Neon function **`smartcharge`**. Not in source code, `.env`, logs, tests, reports, screenshots or PROGRESS.md.
* Env vars are per deployment: a redeploy must carry **all** existing variables (`REGISTRATION_KEY` …) plus `GEMINI_API_KEY`.
* Verify after deploy: variable names listed (values hidden), `REGISTRATION_KEY` present, health 200, unauthenticated calls 401, WB-001 syncing, and one real answer in the app with the **Gemini** badge (Twin "Explain this scenario" + Assistant, Arabic and English).
* **Rotate:** create a new key in AI Studio → redeploy with the new value (all other variables carried over) → verify → delete the old key in AI Studio.
* **Remove:** redeploy without `GEMINI_API_KEY` (all other variables carried over). The app keeps working with the Offline AI.
* If Google reports quota/rate limits or asks for billing: do not enable billing — the Offline AI covers the demo.

**Status on 2026-11-18:** key **configured** — Neon deployment **#3** (same bundle as #2, env names `GEMINI_API_KEY` + `REGISTRATION_KEY`). Live checks pass; the backend's real Gemini check passes (agent 2.1 s, planner AR + EN). Gemini replies are shown as plain text (markdown stripped). WB-001 syncs to #3 (verified, fw 1.6.1). Still to see: the **Gemini** badge on a paired phone. Remove = redeploy with `--env GEMINI_API_KEY=` (empty deletes it). Evidence: `10_Test_Logs/deploy3_gemini_SUMMARY.md`.

### 6. 3D vs 2.5D (decision)
The spec allows a 2.5D fallback. The Twin scene is a **self-drawn 2.5D layered illustration with parallax** (`RunScene`, Flutter `CustomPainter`):
* **Offline by construction** — no model file, no WebView, no CDN; the `.glb` viewers for Flutter on Android (`model_viewer_plus`, `flutter_3d_controller`) render through a WebView + JavaScript, which adds a heavier, less predictable rendering path on mid-range phones.
* **No third-party artwork/licence risk** — generic car drawn in code, no brand (see `smartcharge/assets/LICENSES.md`).
* **APK growth +0.79 MB** (limit 8 MB).
* Same interactions as required: drag to rotate (parallax yaw/pitch), pinch to zoom, double-tap to reset, slow idle sway; all animations driven by simulated values.
A real `.glb` scene can be added later behind the same `RunVisuals` mapping if wanted.

### 7. Performance
* Simulator at **600×**: physics cost per 250 ms tick reduced from **17.6 ms → 4.6 ms** (PC, debug JIT) by a 1 s physics step at 600× only (all safety timers are in seconds; only the over-voltage vote window becomes 5 s) and caching the house-load lookup per simulated minute.
* Scene: one `Ticker`, one `CustomPainter` inside a `RepaintBoundary`; it stops ticking when the tab is hidden (`TickerMode`) or with reduce-motion.
* **Not yet measured on a phone** (no device connected during this run): fps / frame times with DevTools on a mid-range Android phone are pending — see §9.

### 8. Tests
`flutter analyze`: no issues. Flutter: **362 passed / 2 skipped** (baseline 298 / 1; the 2nd skip is the screenshot tool `qa/demo_tour_capture_test.dart`, run on demand). Backend: **98/98** (unchanged). New: `test/demo_mode_test.dart` (Arabic/English intents, number checks, refusals, Gemini fallback on no-key/timeout/offline/empty, badges, scene state mapping, reduce-motion, 2.5D render without network, offline planner, offline missions, 9-step tour, isolation) and `test/twin_run_test.dart`. Logs: `Delivery/10_Test_Logs/demo_mode_*.txt`.
Three older tests were updated because the spec removes their dead-ends: Planner "not paired → error", Lab "AI unavailable when not paired", Planner "AI unavailable → enter manually" — they now assert the offline answers instead.

### 9. Still to do on a real phone (needs you)
1. Install 1.7.0, run the tour **online with Gemini** (after the key is configured) and **in airplane mode** — check the badges switch between *Gemini* and *Offline AI*.
2. Measure the scene fps with DevTools (Performance overlay) during a 600× run.
3. Screen-record the tour. The sequence in `Delivery/screenshots/demo_tour/` (24 PNG, Arabic + English) was rendered by the Flutter engine on the PC, not recorded on a phone.

---

## العربية

### ١. ما الجديد
* **ذكاء اصطناعي مع بديل تلقائي:** Gemini (من السيرفر، خلال 8 ثوانٍ) وإلا **الذكاء الاصطناعي على الهاتف (Offline AI)**. كل إجابة عليها شارة: *Gemini* أو *Offline AI*. لا تظهر رسالة خطأ خام أبدًا.
* **التوأم الرقمي ← تبويب «مباشر»:** مشهد 2.5D للسيارة والجهاز والكابل، خانات الخطة قابلة للتعديل، بطاقة الخطة، زر **تشغيل في المحاكاة** (كارت RFID افتراضي ← كونتاكتور ON افتراضي ← قدرة وطاقة وتكلفة ونسبة بطارية تقديرية مباشرة)، سرعات 1× / 10× / 60× / 600×، حقن أحداث (هبوط جهد، انقطاع، زحف تيار، فصل حساس، كونتاكتور ملحوم)، بطاقة Edge-AI مع الشرح، ملخص الجلسة وبطاقة شريحة 650.
* **المخطِّط والمهام بدون إنترنت:** الهدف يُفهم ويُحسب على الهاتف («تحقق محلي»)، والمهمة تنتظر موافقتك ثم تعمل على الجهاز الافتراضي فقط.
* **جولة العرض:** 9 خطوات، بالعربية افتراضيًا مع الإنجليزية، التالي/السابق، تعمل بدون إنترنت. من الإعدادات ← «جولة العرض».
* **تقليل المؤثرات:** من الإعدادات — مشهد ثابت مع القيم.

### ٢. تشغيل العرض
1. ثبّت `SmartCharge-1.7.0.apk`.
2. الإعدادات ← الاتصال ← **المحاكي**. يظهر الشريط البنفسجي «وضع المحاكاة — لا يوجد تحكم في أجهزة حقيقية» في كل الشاشات.
3. (اختياري لـ Gemini) اربط التطبيق بالسيرفر وفعّل المفتاح على السيرفر. بدونهما يعمل كل شيء بالذكاء الاصطناعي على الهاتف.
4. الإعدادات ← **جولة العرض**، واقرأ التعليق في كل خطوة ثم «التالي».

| # | الخطوة | ما يظهر |
|---|---|---|
| 1 | لوحة التحكم (محاكاة) | الحالة والجهد والتيار والقدرة — كلها محاكاة |
| 2 | تفويض RFID افتراضي | لا شحن بدون كارت |
| 3 | الهدف بالكلام | «عايز العربية تكون جاهزة الساعة 7 الصبح» ← فهم الميعاد 07:00، والباقي من إدخال المقدّم |
| 4 | الخطة + الشرح | ساعة محاكاة 21:00: انتهاء ≈ 03:02، 22.2 ك.و.س، ≈ 48 جنيه، ممكنة؛ شرح من 8 خطوات مع الشارة |
| 5 | تشغيل 600× | جزيئات الطاقة، ضوء أخضر نابض، شريط البطارية يرتفع |
| 6 | حقن عطل | زحف التيار ← تصنيف Edge-AI وشرح |
| 7 | إيقاف الأمان | نبض أحمر، «إيقاف أمان»، الكونتاكتور OFF |
| 8 | الملخص + شريحة 650 | الطاقة والمدة والتكلفة التقريبية وبطاقة الشريحة |
| 9 | ما لا يستطيعه النظام | حقائق ثابتة: لا شحن بدون كارت، لا تحكم في الأطراف، لا تغيير للتيار، لا قراءة للنسبة الحقيقية |

### ٣. المحاكاة مقابل الحقيقة
كل القيم في وضع المحاكاة مُعلَّمة «محاكاة»، ونسبة البطارية **تقديرية من قيمة البداية التي تدخلها**، والتكلفة تقريبية ≈. لا يوجد أي مسار من المحاكاة أو التوأم أو المهام أو الذكاء الاصطناعي إلى أوامر ESP32 الحقيقية (مثبت باختبارات العزل). الوضع الحقيقي لم يتغير.

### ٤. مفتاح Gemini
* يُنشأ من **Google AI Studio** مع إبقاء **الفوترة معطلة** (المجاني فقط).
* يُخزن **فقط** كمتغير بيئة `GEMINI_API_KEY` على دالة Neon `smartcharge` — لا في الكود ولا الملفات ولا السجلات ولا التقارير.
* عند إعادة النشر تُنقل **كل** المتغيرات الموجودة (`REGISTRATION_KEY` …) مع المفتاح، ثم التحقق (السيرفر 200، الطلبات غير الموثقة 401، WB-001 يتزامن، وإجابة حقيقية بشارة Gemini).
* **التدوير:** مفتاح جديد ← إعادة نشر ← تحقق ← حذف القديم من AI Studio. **الإزالة:** إعادة نشر بدون المفتاح؛ التطبيق يكمل بالذكاء الاصطناعي على الهاتف.
* **الحالة اليوم:** المفتاح مضبوط على السيرفر (النشر رقم 3) واختبار Gemini الحقيقي من كود السيرفر ناجح. WB-001 يتزامن مع النشر رقم 3 (تم التحقق). المتبقي: رؤية شارة Gemini على هاتف مربوط.

### ٥. المتبقي على هاتف حقيقي
تجربة الجولة متصلًا مع Gemini وفي وضع الطيران، قياس عدد الإطارات في الثانية للمشهد بـ DevTools، وتسجيل الشاشة. الصور الحالية في `Delivery/screenshots/demo_tour/` مولّدة بمحرك Flutter على الكمبيوتر.
