# SMARTCHARGE — Defense live-demo script

Everything below runs **without mains**: the wallbox stays on the relay-OFF firmware (GPIO12 held LOW), the 230 V side
is disconnected, and the contactor is never energized. State this at the start — it is a feature, not a limitation:
the demo shows the control, safety and AI chain; mains switching needs the signed commissioning checklist.

---

## 1. The morning of the defense (setup checklist)

**Before Monday (once):** the wallbox must run firmware **1.7.2 relay-OFF** (it accepts the `http://` laptop backend) and be provisioned to the laptop (`provision_demo.py`). Serial `ver`/boot line must show `1.7.2` and `RELAY HW DISABLED`.

### Bring
Laptop + charger · phone with SmartCharge **1.8.0** installed (`Delivery/03_App/SmartCharge-1.8.0-demo-laptop-backend.apk` — its backend address is preset to `http://10.199.95.247:8787`; if the laptop gets another IP, change it once in Settings → Connection) · ESP32 wallbox box (TFT, RFID reader) · its 5 V adapter ·
USB cable · **2 RFID cards** (Owner + one not enrolled) · this script printed.

### Power-on order (≈ 10 min)
| # | Step | Check |
|---|---|---|
| 1 | Phone: turn on the **hotspot** (same name/password the ESP32 already knows). | — |
| 2 | Laptop: join the phone hotspot. **Laptop on battery if possible** (less sensor noise via the laptop charger). | `ipconfig` shows an address like `10.x.x.x` |
| 3 | Double-click **`start_demo.bat`** (in `D:\app`). If the AI should be online, first open a terminal, `set GEMINI_API_KEY=…`, then run `start_demo.bat` from that terminal. | Window shows **"SMARTCHARGE DEMO BACKEND"**, the laptop address and `AI: ONLINE` or `AI: OFFLINE`. First run only: Windows Firewall asks → **allow Node.js on Private networks**. |
| 4 | Power the wallbox: 5 V adapter on, then USB to the laptop. | TFT boots, then "Tap your card" / "No AC - no mains". Serial (optional): `fw 1.7.2`, `RELAY … HW DISABLED`. |
| 5 | **Only if the laptop IP changed since the last time** (compare with the address in step 3): `python firmware\tools\provision_demo.py` | It prints `OK: ESP32 now syncs with http://<laptop>:8787` and a **pairing code**. |
| 6 | Phone app → Settings → Connection → **Internet (cloud)** → backend address `http://<laptop IP>:8787` (shown by start_demo) → PAIR with the 8-digit code (TFT, or step 5) → CONNECT. Skip if still paired. | Dashboard shows the wallbox **LIVE**. |
| 7 | Quick checks: browser `http://<laptop IP>:8787/api/health` → `{"ok":true…}` · app dashboard shows `No AC` (true: no mains) · Mission Control shows `AI ONLINE` or `AI OFFLINE`. | — |
| 8 | Open on the laptop (for the examiners' screen): `docs/DEFENSE_GUIDE.md`, `Testing/31_False_Voltage_Without_Mains_fw171.md`, the PR page. | — |

---

## 2. Demo flow (≈ 12 min) — what to do and what to say

| # | Do | Say |
|---|---|---|
| 1 | Show the box and the TFT. | "SMARTCHARGE is a smart wallbox in front of a Mode-2 charger. The ESP32 authorizes with RFID, measures voltage and current, and drives — through a transistor and a relay — **only the coil** of a contactor. Today mains is disconnected and the relay is hardware-disabled; everything you see is the real firmware." |
| 2 | Point at "No AC - no mains" on the TFT and the app. | "There is no mains, so it shows **No AC, 0 V**. Earlier it showed ~120 V here: noise from the 5 V adapter multiplied by the calibration factor. I measured it — 100 Hz ripple — and the firmware now only accepts a real 50 Hz sine above 150 V. A wrong reading is never shown as a measurement." |
| 3 | (optional) Show the recorded RFID test: `firmware/test_results/rfid_*` / Testing reports — 5/5 real cards granted/denied correctly (with mains present). | "With mains the reader grants enrolled cards and denies unknown ones; tested with 5 real cards." |
| 4 | Tap the **Owner** card (then the unknown card — same result). | "Even the authorized card is ignored now — there is no mains, so the wallbox does not even start an authorization (serial: `card ignored: grid unavailable`). With mains, the card would issue a one-time authorization ID, valid 60 s, required for START. The relay can never switch on without valid mains." |
| 5 | App dashboard (LIVE). | "The phone gets the live data through the backend on my laptop: ESP32 → backend → app. Every value carries its source: REAL, UNVERIFIED, SIMULATED." |
| 6 | Mission Control → ask the AI: "How is the charging going?" | AI **online**: "The AI only uses tools; the chips under the answer show where each number came from." AI **offline**: "No internet → the app says AI offline and the Offline AI answers, marked as such. The AI is advisory only." |
| 7 | Ask: "please resume charging". | "The AI is not allowed to switch anything on: RESUME is refused by the backend **and** by the ESP32. It may only propose STOP or PAUSE, which I must approve." |
| 8 | Sessions / History tab. | "Sessions, events and energy history. Energy without mains is never counted." |
| 9 | Digital Twin / Planner: "Car ready by 7 AM, 20 % → 80 %". | "The Digital Twin is a deterministic energy model, not machine learning. Results are labelled SIMULATED; the car's battery % is the user's input — the wallbox cannot read it (no control pilot)." |
| 10 | Simulator (Settings → Connection → Simulator, or the dashboard card) → run a scenario. | "For a full charging session without mains I use the in-app Simulator: purple **SIMULATION** banner, nothing reaches the real wallbox." Switch back to Internet (cloud) afterwards. |
| 11 | Close: tests + limitations. | "878 firmware host checks (15 suites), 113 backend, 371 Flutter tests; real-hardware results are documented separately. Open items: sensor noise, then the commissioning checklist before any mains test." |

---

## 3. If something fails

| Problem | Symptom | Do this (≤ 1 min) | Say |
|---|---|---|---|
| **Hardware / ESP32** dead or TFT blank | App not LIVE | Dashboard → tap **"Wallbox not responding? Run the SIMULATION demo"** | "I switch to the clearly labelled simulation; no real values are shown." |
| **Wi-Fi** (phone hotspot) | ESP32 / app offline | Re-enable hotspot; wait 30 s; ESP32 reconnects by itself. Still offline → SIMULATION card. | "The wallbox keeps working locally; only remote data is missing." |
| **Backend** window closed / crashed | App: "No connection to the backend" | Double-click `start_demo.bat` again (data is kept). | — |
| Laptop got a **new IP** | App and ESP32 cannot reach the backend | `python firmware\tools\provision_demo.py` → new pairing code → app Settings → Connection → new address → PAIR. | — |
| **AI** offline / no internet | Mission Control "AI OFFLINE" | Continue with the Offline AI (Assistant tab). | "The AI needs internet; everything safety-related works without it." |
| **Sensor noise** (voltage shows No AC, current shows a few amps with nothing connected) | — | Do not hide it. | "Measured noise from the adapter and a ground loop; the fix is a filtered supply and a star ground. The firmware already refuses to treat it as mains." |
| Windows Firewall blocks port 8787 | Phone cannot open `/api/health` | Windows Security → Firewall → Allow an app → Node.js → **Private** ✔ | — |
| Everything fails | — | Simulator + the recorded results (`Testing/27_*`, `28_*`, `31_*`) + the PR. | — |

**Never** during the defense: connect mains, flash a DEMO/commissioned firmware, or clear faults to make a screen look better.
