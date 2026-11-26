# SmartCharge — Smart EV Wallbox for an Egyptian home

> **Software FROZEN at v1.5.0 (Run 7, 2026-10-28).** Snapshot: `D:\app\_release_v1.5.0_20261028\` (+ `MANIFEST.txt`).
> App 1.5.0+6 (`SmartCharge-1.5.0.apk`, sha256 `2571f00c…a3f882`) · firmware Run 7 build (compiled, **not flashed**) ·
> backend Run 7 bundle prepared (sha256 `eff71510…84bbfe`) — **live backend still deployment #1 (2026-10-13)**: the deploy was
> stopped at pre-check 2 (hosting CLI not logged in). See `Deploy_Forecast_Endpoint.md`.

**English below · العربية بالأسفل**

## What it is
An ESP32 wallbox that authorizes EV charging with RFID cards, switches the outlet through a relay-driven contactor, measures voltage (ZMPT101B) and EV current (**SCT-013-100 "100A/1V", the only current sensor**), shows status on a TFT, and talks to a Flutter app (local Wi-Fi or internet relay). Around it: a safety-isolated **Simulator / Digital Twin**, an **AI charging assistant** (virtual execution only), an **advisory edge-AI anomaly detector** running on the ESP32, and **Egyptian tariff/billing** tools (segmented tariff, cliff warning, bill check).

Safety: protection is hardware (MCB C25, RCCB 30 mA, VA-Protector). Software never replaces it. Nothing in SIM, AI or anomaly paths can reach GPIO/relay/contactor (tested).

## Repository map
| Path | Content |
|---|---|
| `firmware/smartcharge_wallbox/` | ESP32 firmware (Arduino core 3.3.12), `sketch.yaml` = min_spiffs |
| `firmware/test/` | host C++ tests (anomaly, load manager, relay logic, power calc, CT config, undervoltage, comm link) |
| `firmware/tools/` | serial tools: `serial_tool.py`, `backup_restore.py`, `provision_wifi.py`, … |
| `smartcharge/` | Flutter app (Android-first, web build for QA) |
| `cloud/` | backend (Neon Function, Node 22): pairing, relay, assistant, forecast |
| `edge_ai/` | Python pipeline: datasets, Egypt load model, bill calibration (Run 7), models, exports, tests |
| `Edge AI/` | run briefs, run reports, bring-up kit, screenshots, this package |

## Build
```
# Firmware (compile only; partition from sketch.yaml)
"%CLI%" compile --libraries D:\app\firmware\libraries --output-dir D:\app\firmware\build_run7 D:\app\firmware\smartcharge_wallbox
# App
cd D:\app\smartcharge && set HOME=%USERPROFILE%
D:\src\flutter\bin\flutter.bat build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=https://br-ancient-butterfly-b94k3ia3-smartcharge.compute.c-7.eu-central-1.aws.neon.tech
D:\src\flutter\bin\flutter.bat build web --release --dart-define=CLOUD_URL=https://br-ancient-butterfly-b94k3ia3-smartcharge.compute.c-7.eu-central-1.aws.neon.tech
# Backend tests
cd D:\app\cloud && npm test
# Edge AI pipeline + tests
cd D:\app\edge_ai && python training/run_all.py --skip-download && python training/bill_calibration.py && python -m pytest -q tests
```
`%CLI%` = `C:\Users\dwida\AppData\Local\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`.
Flashing: only via `Edge AI/Hardware_BringUp.md` (backup → flash → restore).

## Run 7 in one paragraph
STOP is always accepted (also while OFFLINE); the July 2026 bill (352 kWh) reproduces **462.0 EGP** with the pre-August
table; the current table from 1 Aug 2026 is used as **≈**; the household model is calibrated to that bill with Cairo
weather and gives ≈ kWh for every month (kept apart from real bills); every non-measured number carries one label,
**"تقريباً" / "≈ Approx."**; the Cost tab warns before the **650 kWh** cliff with the ≈ EGP impact.

## Run / demo
1. Install `SmartCharge-1.5.0.apk` (this folder). Default language Arabic; Settings → Egyptian household → Language.
2. Connection = **Simulator** (no hardware). The purple banner shows SIMULATION MODE everywhere.
3. Dashboard → flask icon → Virtual wallbox → **Demo scenario** icon → START DEMO (≈ 3.7 min, 8 steps, tap APPROVE at step 5).
4. Egyptian presets in the Simulator: summer evening sag, brownout → VA-Protector trip, 90-min outage, surge on restore.

---

# SmartCharge — شاحن ذكي للعربية الكهربا في بيت مصري

## إيه هو
شاحن حائطي بـ ESP32: بيسمح بالشحن بكارت RFID، بيفتح ويقفل المخرج بـ contactor عن طريق ريليه، بيقيس الجهد (ZMPT101B) وتيار العربية (**SCT-013-100 «100A/1V» — حساس التيار الوحيد**)، بيعرض الحالة على شاشة TFT، وبيتكلم مع تطبيق Flutter (واي فاي محلي أو إنترنت). وحواليه: **محاكي وتوأم رقمي** معزول عن الأجهزة، **مساعد شحن ذكي** (تنفيذ افتراضي بس)، **كشف أعطال بالذكاء الاصطناعي على الـ ESP32** (استشاري)، وأدوات **التعريفة المصرية** (الشرائح، تحذير القفزة، مراجعة الفاتورة).

السلامة: الحماية في الأجهزة (قاطع C25، RCCB 30 mA، VA-Protector). البرنامج مش بديل عنها. ولا حاجة في المحاكي أو الذكاء الاصطناعي تقدر توصل للريليه (متختبر).

## التشغيل والعرض
1. نزّل `SmartCharge-1.5.0.apk` من الفولدر ده. اللغة الافتراضية عربي.
2. الاتصال = **Simulator**. الشريط البنفسجي بيبين وضع المحاكاة في كل الشاشات.
3. لوحة الشحن ← أيقونة الدورق ← الشاحن الافتراضي ← أيقونة **Demo scenario** ← START DEMO (حوالي ٣٫٧ دقيقة، ٨ خطوات، دوس APPROVE في الخطوة ٥).
4. البناء والـ flashing: الأوامر فوق، والـ flashing بس عن طريق `Edge AI/Hardware_BringUp.md`.

Docs: `Architecture.md` · `Results.md` · `Limitations_and_FutureWork.md` · `User_Manual_AR.md` · `CHANGELOG.md` · `Deploy_Forecast_Endpoint.md`.
