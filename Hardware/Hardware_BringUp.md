# Hardware Bring-Up Kit — SmartCharge EV Wallbox (Run 5)

دليل خطوة بخطوة **لتنفذه أنت** على الـ bench. لم يتم أي flashing أو أوامر hardware أثناء التطوير.
كل خطوة فيها: الأمر، النتيجة المتوقعة (Expected)، وخانة فاضية للنتيجة الفعلية (Actual).

> ## ⚠️ تحذيرات السلامة (Mains safety) — اقرأها قبل أي خطوة
> - **ممنوع تشتغل على 230 VAC (mains) لوحدك.** لازم شخص تاني موجود ويعرف يفصل الكهرباء.
> - أي توصيل/فك لأسلاك الـ contactor أو الـ ZMPT101B أو الـ SCT-013 يتم والـ **MCB مفصول (OFF)** ومتأكد بالـ multimeter إن مفيش جهد (**test before touch**).
> - الـ RCCB 30 mA Type A والـ MCB C25 والـ VA-Protector (OC 22 A / OV 250 V / UV 190 V) هي الحماية الحقيقية. الـ firmware والـ Edge AI **advisory / software only** ومش بديل عنها.
> - الـ SCT-013-100 (100A/1V) **clamp** حوالين سلك واحد (phase) بس — مش حوالين الكابل كله.
> - ممنوع تشغّل الـ contactor على حمل حقيقي قبل ما خطوة 4 تنجح كاملة.
> - الـ firmware الافتراضي فيه `RELAY_HW_DISABLED=1` (GPIO12 دايمًا LOW). أي build بـ relay شغال يحتاج موافقتك الصريحة (`DEMO_MODE`).

الأدوات: `arduino-cli` (المسار في `handoff.md §6`)، Python + `pyserial`، الـ ESP32 على **COM7**.
`CLI = C:\Users\dwida\AppData\Local\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`

---

## 1. Backup — نسخة احتياطية للـ Card Directory والإعدادات

| | |
|---|---|
| الأمر | `cd D:\app\firmware\tools` ثم `python backup_restore.py export backup_before_flash.txt` |
| بعدها | `python backup_restore.py verify backup_before_flash.txt` |
| Expected | `backup OK: N card(s), … crc ……` — N = عدد الكروت (`card list`). الملف فيه `backup cfg`, `backup cal`, `backup card …` |
| ملاحظة | الـ firmware الحالي على الجهاز لو أقدم من Run 5 مش هيعرف أمر `backup export`. في الحالة دي سجّل يدويًا: `card list` (اكتب الـ UID كامل من `[rfid]` log)، `cal ?`، `status`. |
| ملاحظة | **لا يتم تصدير الـ Wi-Fi password ولا الـ cloud device secret** (secrets). |
| Actual | ……………………………………………… |

## 2. Flash بالـ partition الصحيح (min_spiffs) ثم Restore

الـ firmware **لازم** `PartitionScheme=min_spiffs` (app 1.875 MB). الـ build بالـ default partition بيفشل عمدًا (`#error`).
الـ NVS في الجدولين في نفس المكان (`0x9000`, 20 KB)، والـ upload العادي **مش بيعمل erase** للـ flash كله، فالكروت والـ Wi-Fi والمعايرة **متوقع إنها تفضل**. الـ backup احتياط.
(حسب `handoff.md §8g` الجهاز ممكن يكون شغال بالفعل بـ build `min_spiffs` — يبقى مفيش تغيير partition أصلًا.)

| | |
|---|---|
| Build (اختياري، متعمل) | `"%CLI%" compile --libraries D:\app\firmware\libraries --output-dir D:\app\firmware\build_run5 D:\app\firmware\smartcharge_wallbox` (يقرأ `sketch.yaml`) |
| **Flash** | `"%CLI%" upload -p COM7 --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs --input-dir D:\app\firmware\build_run5 D:\app\firmware\smartcharge_wallbox` |
| Expected (serial `python serial_tool.py log 15 --reset`) | ` PARTITIONS: app0 1920 KB (min_spiffs OK), nvs @0x9000 20 KB` و `MEASUREMENT: REAL ADC1 (… I_ev=SCT-013-100 100A/1V GPIO34; no house CT)` |
| تحقق | `python serial_tool.py cmd "card list"` → نفس الكروت · `cal ?` → نفس المعاملات |
| Restore (لو حاجة ناقصة بس) | `python backup_restore.py restore backup_before_flash.txt` ثم power cycle |
| Wi-Fi لو اتمسحت | `python provision_wifi.py` (إنت اللي بتكتب الـ password) |
| Cloud لو اتمسح | serial: `cloud provision <URL> <REGISTRATION_KEY>` ثم `cloud pair` |
| Actual | ……………………………………………… |

## 3. Boot و self-test (regression للحاجات اللي اتأكدت قبل كده)

| Check | Expected | Actual |
|---|---|---|
| Boot screen على الـ TFT | "Starting…" ثم "Please scan RFID" | …… |
| `tft health` | `0x0A=9C`, `0x0B=FC` | …… |
| كارت Owner (`..E8:06`) | "Checking card…" ~1.2 s ثم Access Granted / Charging Ready | …… |
| كارت مش مسجل (`..23:07`) | Access Denied | …… |
| TFT meter line | `EV sensor only - no house CT` (أو تحذير AI(SIM) لو الـ SIM stream بيطلع warning) | …… |
| `[stat]` log | `relay=OFF gpio12=0` في الـ default build | …… |
| `status` JSON | `loadManagement.state = "DISABLED"`, `source = "NONE"`, `config.ct = "SCT-013-100"` | …… |
| `status` JSON (Run 6) | `device.config.undervoltage = {stopBelowV:195, stopAfterS:10, resumeAtV:200, resumeAfterS:30, protectorTripV:190}`، `power.undervoltage.phase = "OK"`، `link.state = "ONLINE"`، `device.stack.anomaly.free` موجود | …… |
| `uv` (serial) | `[uv] state=OK pause<195.0 V for 10 s, resume>=200.0 V for 30 s, protector trip 190 V` | …… |
| `uv 190 10 200 30` (لازم يترفض) | `ERR uv: stop threshold must be above the 190 V VA-Protector trip` — والقيم القديمة فاضلة | …… |
| Comm-loss (بدون contactor حقيقي): التطبيق متوصل، اقفل Wi-Fi الموبايل > 15 s | `[link] OFFLINE (app lost)`، الـ TFT: `OFFLINE - local only` (أو `- charging continues` أثناء جلسة)؛ الكارت لسه بيوقف الجلسة، و STOP من بعيد مقبول (Run 7) بينما START من بعيد مرفوض `OFFLINE`؛ لما ترجع: `RECONNECTED - syncing` ثم `[link] ONLINE: N buffered samples synced` | …… |

## 4. Relay ثم contactor coil

**4a — Relay بدون contactor** (اتعمل قبل كده، `handoff §4 Step 3`): `relay_test` build، الـ relay بيعمل click كل 2 s والـ LED بيتبعه.
Expected: click + LED، وعند الـ boot مفيش click و `strap=OK gpio12_at_boot=LOW(OFF)`. Actual: ……

**4b — Contactor coil test (mains OFF / per safety procedure)**
1. MCB OFF، اتأكد بالـ multimeter.
2. وصّل الـ coil بس (مفيش load على مخرج الـ contactor، مفيش عربية).
3. شخص تاني جنبك. MCB ON.
4. استخدم `DEMO_MODE=1 RELAY_HW_DISABLED=0` build (محتاج موافقتك) — كارت Owner → START من التطبيق.
Expected: الـ contactor يقفل (صوت)، `[relay] ON`، بعد 60 s auto-stop، وأي STOP/كارت/fault يفتح فورًا. Actual: ……
5. بعد التجربة **ارجع للـ main build (`RELAY_HW_DISABLED=1`)**.

## 5. فحص الحساسات (Sensors)

**EV current sensor: SCT-013-100 "100A/1V"** — voltage output، **internal burden**، **مفيش external burden resistor**. Nominal scale = **100 A لكل 1 V RMS** قبل المعايرة. ده الحساس الوحيد للتيار (GPIO34). **مفيش house CT** (GPIO36 مش مستخدم).

| Check | الطريقة | Expected | Actual |
|---|---|---|---|
| مفيش burden خارجي | فحص بالنظر على الـ PCB/الأسلاك | مفيش resistor على طرفي الـ CT | …… |
| Bias | multimeter DC بين GPIO34 و GND والـ CT مركّب ومفيش تيار | ≈ **1.65 V** (مسموح 1.40–1.95 V) | …… |
| Idle ADC | `meter` و `cal ?` بدون تيار | `I_car … OK`، الـ mean ≈ 1650 mV، p-p صغير | …… |
| Noise floor | `[stat] I=` على مدار 1 دقيقة بدون حمل | < 0.3 A (القيم تحت 0.3 A بتتحسب 0). **سجّل القيمة الفعلية** | …… |
| إشارة الشحن | عند 16 A / 20 A | 0.16–0.20 V RMS = 0.45–0.57 V p-p | …… |
| ZMPT101B | `meter` والـ grid موجود | `V … OK`، ضبط الـ trimmer لحد ما مفيش clipping (min > 150 mV، max < 3100 mV) | …… |

ملاحظة: دقة التيار تحت ~1 A محدودة (ADC noise).

## 6. المعايرة (Calibration) مقابل reference meter

1. Reference: clamp meter للتيار + multimeter (True RMS) للجهد.
2. حمل مقاومي معروف (مثلًا سخان 2 kW) — **مش العربية** في أول مرة.
3. اقرأ `V_ref`, `I_ref` من الأجهزة و `V_fw`, `I_fw` من `[stat]`.
4. الجهد: `cal v <V_ref / V_pin_rms>` · التيار: `cal i1 <factor>` حيث `factor = 100 × I_ref / I_fw` (لو الـ nominal 100).
5. `cal ?` → `factor … (reference)`؛ الـ app تبين CALIBRATED في Settings → Sensor & calibration.
6. كرر عند 16 A و 20 A بالعربية: الفرق المقبول ±2 %.

| | V_ref | V_fw | I_ref | I_fw | factor v | factor i1 |
|---|---|---|---|---|---|---|
| Heater | | | | | | |
| EV 16 A | | | | | | |
| EV 20 A | | | | | | |

## 7. Edge AI على الجهاز في وضع SIM — قياسات

الـ default build بيشغّل الـ anomaly detector على الـ SIM stream (`AnomalySimStream.h`، 2845 frame).

| Metric | المصدر | Expected | Actual |
|---|---|---|---|
| Inference time | `[anomaly] … stepUs=` | (غير مقاس — سجّله) | …… µs |
| Free heap | `[stat] heap=` | > 100 KB | …… |
| Task stack watermark (Run 6 — مضاف فعلًا) | `[stat] stackFree anomaly=<free>/6144 metering=…/6144 cloud=…/12288 rfid=…/4096 loop=…/8192 B` كل 10 s، و `status` JSON → `device.stack.anomaly.free` (و `anomaly.stackFreeBytes`). القيمة = أقل عدد bytes **ما اتستخدمش أبدًا** من الـ stack من ساعة الـ boot (`uxTaskGetStackHighWaterMark`) | anomaly > 1024 B، باقي الـ tasks > 512 B. سجّل القيم بعد ~47 دقيقة (SIM pass كامل) | anomaly …… B · metering …… · cloud …… · rfid …… · loop …… |
| Warnings per SIM pass | `[anomaly] warnings=` بعد ~47 دقيقة | **10** (نفس الـ C test) | …… |
| Model | telemetry `anomaly` | `anomaly-v2.0.0-egypt-evonly`, `labels: MODEL: PUBLIC+SYNTHETIC+MODELED-EGYPT DATA, SIMULATED` | …… |

> **Undervoltage على الـ bench (Run 6):** متجربش بجهد mains واطي حقيقي من غير variac ومشرف. الاختبار الآمن: `meter test vscale 0.84` (230 V × 0.84 ≈ 193 V) في build الـ `RELAY_HW_DISABLED=1` أثناء جلسة → بعد 10 s: `CHARGING_PAUSED … undervoltage`؛ `meter test off` → بعد ≥ 30 s عند ≥ 200 V والـ 120 s الأدنى بين تحويلات الـ relay: `Charging resumed automatically`. Actual: ……

## 8. التحويل لـ REAL وجمع جلسات طبيعية وإعادة التدريب

1. Build بـ `-DANOMALY_SOURCE=1` (REAL، EV-only — مفيش house CT): `"%CLI%" compile --build-property "compiler.cpp.extra_flags=-DANOMALY_SOURCE=1" --libraries … --output-dir D:\app\firmware\build_run5_real D:\app\firmware\smartcharge_wallbox` ثم upload زي خطوة 2.
2. Auto-pause يفضل **OFF** (`ANOMALY_AUTO_PAUSE 0`).
3. اجمع 5–10 جلسات شحن طبيعية (16 A و 20 A، لحد الـ taper) + قراءات عداد البيت في Settings → بيانات البيت.
4. اتبع `edge_ai/CALIBRATION_AND_RETRAINING.md` (Run 3 Phase I): CSV بنفس الأعمدة، `i_house` = NaN، `python training/train_anomaly_egypt.py` بعد إضافة بياناتك، قارن الـ FP rate قبل/بعد.
5. ادخل فواتيرك في `edge_ai/config/egypt_household_profile.json` (أو من الموبايل وانسخ الـ JSON) وشغّل `python training/egypt_load.py` للمعايرة.

| | Actual |
|---|---|
| عدد الجلسات | …… |
| FP / 10 h على بياناتك | …… |
| Bill fit MAE | …… |
