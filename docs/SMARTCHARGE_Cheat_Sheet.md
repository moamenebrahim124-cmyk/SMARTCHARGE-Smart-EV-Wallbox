# SMARTCHARGE — One-page cheat sheet (short version of SMARTCHARGE_Engineering_Explained.pdf)

*A guide for the defense: what every part does, why it was built that way, and how to explain it simply.*
*Status: firmware 1.7.2 · app 1.8.0 · November 2026. Prototype, not a certified EVSE.*

---

## 1. The project in one page

SMARTCHARGE is a **smart wallbox** placed in front of an ordinary **Mode-2 portable EV charger** (the cable that comes
with the car). The Mode-2 charger already talks to the car and protects against earth faults. The wallbox adds what a
household is missing:

- **Who may charge** — RFID cards (MFRC522 reader).
- **What happens** — voltage and current are measured (ZMPT101B voltage sensor, SCT-013-100 current clamp).
- **Switching** — an ESP32 microcontroller drives a relay that energizes the **coil** of a contactor; the contactor
  switches the charging circuit.
- **Seeing and planning** — a phone app (local Wi-Fi or through a backend), cost under the Egyptian tariff, a Digital
  Twin for planning, an AI assistant, and a Simulator.

```
 230 V ─► MCB C25 ─► RCCB 30 mA Type A ─► VA-Protector ─► CONTACTOR main poles ─► outlet ─► Mode-2 charger ─► car
                                                             ▲ coil
          5 V ─► relay module ◄── BC547 transistor ◄── ESP32 GPIO12
          ZMPT101B (voltage) ─► GPIO35     SCT-013-100 clamp (current) ─► GPIO34     MFRC522 (SPI) · TFT display
```

**The one sentence to remember:** *the ESP32 is the only thing that can switch the contactor, and it only does so after
an RFID card, with mains present, with no fault, and with fresh measurements; the app, the backend and the AI can only ask.*

---

## 2. The electrical side

### Why a contactor *and* a relay?
A small 5 V relay module can switch a few amps. EV charging is 10–20 A for hours. A **contactor** is a big relay made
for that current. The ESP32 cannot drive a contactor coil (230 V AC) directly, so:

GPIO12 (3.3 V, a few mA) → 1 kΩ → **BC547 transistor** → relay module input → relay contacts → **230 V to the contactor coil**.

The charging current **never** flows through the small relay — only the coil current does.

### Protection (the real safety)
| Device | Job |
|---|---|
| MCB C25 | short circuit / overload |
| RCCB 30 mA Type A | earth leakage (protects people) |
| VA-Protector (OC 22 A, OV 250 V, UV 190 V) | cuts off on bad supply |
| Mode-2 charger | vehicle communication + its own RCD |

The firmware supervision (overcurrent, voltage, sensor faults) is **extra**, not a certified protective function.

### Fail-safe details
- GPIO12 is a strapping pin: a **10 kΩ pull-down** keeps it LOW during reset, so the relay is OFF before any code runs.
- The firmware drives GPIO12 LOW as its very first instruction, and by default **holds it LOW forever**
  (`RELAY_HW_DISABLED=1`). A build that may switch the relay only compiles with an explicit, signed hardware checklist.

---

## 3. The firmware (ESP32)

### A state machine
The wallbox is always in exactly one state: `IDLE`, `AUTH_REQUIRED`, `READY`, `CHARGING`, `PAUSED`, `COMPLETED`,
`FAULT`, `GRID_OFF`. Every input (RFID, app, cloud, serial, AI) goes through the **same** controller methods, so the
rules are checked in one place.

### Measuring AC correctly (simple version)
The ADC samples the voltage and current 4 000 times per second. Every 200 ms (10 mains cycles = one *window*):
1. **Remove the DC offset**: the sensors sit on a ~1.65 V bias; the firmware subtracts the window's average.
2. **RMS** (the "effective" value): square every sample, average, take the square root.
3. **Active power** P = average of (v × i) — this automatically includes the phase shift (power factor).
4. **Frequency** from the times where the voltage crosses zero going up.

### "No AC" — a real bug found and fixed on the bench
With **no mains connected**, the app once showed ~120 V. Measurement showed why: the 5 V adapter that powers the
voltage sensor has **100 Hz ripple**, made worse by a ground loop through the laptop charger. That noise (≈ 0.1–0.26 V at
the pin) × the calibration factor (840) looks like 80–220 V.
**Fix:** a reading counts as mains only if it is ≥ 150 V **and** shows clean 50 Hz zero crossings **and** has a sine
shape. Otherwise the wallbox shows **No AC, 0 V**, counts no energy, and will not start. (Real mains behind the
VA-Protector is never below 190 V, so nothing real is lost.)

### Safety layers that can switch the relay OFF
| Layer | What it checks |
|---|---|
| RelayLogic | ON only after an authorized START; minimum 30 s OFF between switchings |
| Coil interlock | no fault, control loop alive (heartbeat < 2 s, checked by an independent timer), fresh valid measurement, mains present at turn-on, no simulation active, max ON time |
| Controller supervision | overcurrent (limit + 0.5 A for 2 s), over/under-voltage, sensor faults, stale data, welded contactor (current while it should be open) |
| Hardware | watchdog reset → pin returns to the pull-down → relay OFF |

### Tests without hardware
The decision logic is plain C++ without Arduino calls, so it is compiled and tested on the PC: **15 suites, 878
checks** (`firmware/test/run_all.sh`), e.g. "100 Hz ripple must never look like mains", "mains loss during a session
→ relay OFF".

---

## 4. RFID authorization
1. A card is read (MFRC522 on SPI).
2. If its UID is in the card list (stored in flash/NVS) → **ACCESS_GRANTED** and a random **authorization ID** valid 60 s.
3. START must carry exactly that ID, once. A replayed or old START is refused.
4. Tapping the same card while charging stops it.
Cards are identifiers, not cryptographic credentials — fine for a home prototype, stated as a limitation.

---

## 5. Beginner chapter: the backend, the Digital Twin and the AI

### 5.1 What is a backend?
A **backend** is a program on a server (or, in the demo, on the laptop) that other devices talk to over the network.
- The **ESP32** sends its status every few seconds (*telemetry*: state, voltage, current, energy…) and asks
  "any commands for me?".
- The **phone app** asks "what is the latest status?" and can send commands (e.g. STOP).
- They speak **HTTP with JSON** — plain text messages like `{"state":"CHARGING","currentA":9.1}`.
- The backend keeps everything in a **database** (tables: devices, pairings, commands, telemetry history, missions…).

Why not let the phone talk to the ESP32 directly over the internet? Because the ESP32 would have to be reachable
from the internet. With a backend, the ESP32 only makes **outgoing** requests — much safer.

**Pairing:** the wallbox shows an 8-digit code; the app sends it to the backend once and receives a token. After that
the app can only see and control **that** wallbox. Codes expire after 10 minutes; repeated wrong guesses are blocked.

**Commands are re-checked:** the backend checks a command, then the ESP32 checks it again with its own rules. START
can never come from the backend at all — it needs a card at the box.

**Demo setup:** `start_demo.bat` runs the same backend on the laptop (same Wi-Fi as ESP32 and phone), with the database
kept in a file. Plain HTTP is allowed only to a local-network address; on the internet the backend uses HTTPS.

### 5.2 What is the Digital Twin?
A **digital twin** is a computer model of a real thing that predicts how it will behave. Ours models a charging session.

**Inputs:** battery size and current % (typed by the user — the wallbox cannot read the car), target %, charger
current setting, mains voltage, charging efficiency, tariff, deadline.
**Calculation (simplified):**
- energy needed at the wall = capacity × (target % − current %) ÷ efficiency
- power = voltage × current (e.g. 230 V × 16 A ≈ 3.7 kW)
- time = energy ÷ power; cost = energy × the tariff band(s)

**Example:** 60 kWh battery, 20 % → 80 %, 90 % efficiency → 40 kWh at the wall; at 3.7 kW ≈ 10.8 h.
"Ready by 7 AM" → start no later than about 20:10.

It is **deterministic** (same inputs → same result), not machine learning. The same engine exists in the backend
(JavaScript) and in the app (Dart) and both are checked against the same test vectors. Every Twin result is labelled
**SIMULATED**.

### 5.3 What is the AI assistant?
It is a **large language model** (Gemini by default) used in a very controlled way:
- The model **does not see the wallbox directly**. It can only call **tools** the backend offers: "get status",
  "get history", "simulate a plan" (the Digital Twin), "propose STOP/PAUSE".
- The backend checks every tool call (allowed values, right wallbox) and **logs** it.
- The answer shows **"Data used"** chips: *measured*, *measured but uncalibrated*, *SIMULATED*, *your input*. These are
  computed by the backend from the tools that really ran — not from the model's words.
- If the model claims a battery % the user never gave, a correction is added automatically
  ("the wallbox cannot read your car's battery").
- **Advisory only:** it may *propose* STOP or PAUSE; you approve; the ESP32 checks again. It can **never** start or
  resume charging (refused by the backend **and** by the ESP32).
- **Without internet** the app says **"AI offline"** and an **Offline AI** (rules + the Digital Twin, no language
  model) answers, with its own badge.

### 5.4 The edge AI (on the ESP32)
A small **K-means** model (4 clusters) runs on the ESP32 and flags unusual current/voltage patterns (e.g. current
creeping up, voltage sagging under load). It was trained on public and synthetic data, so it is **advisory only**:
it can warn, it cannot switch anything. Its C version gives exactly the same results as the Python reference
(2845/2845 frames).

---

## 6. The app
Flutter, Android first, Arabic by default with English. It can connect three ways: **directly to the ESP32** over
Wi-Fi, **through the backend**, or to the **Simulator**. Rules it follows:
- a value it does not have is shown as "—", never 0;
- simulated values are always labelled **SIMULATION** (purple banner) and never sent to the real wallbox;
- cost uses the Egyptian tiered tariff (approximate values are marked "≈ Approx.").

---

## 7. What was verified on real hardware vs. in software

| On the real ESP32 / box | Only in software (tests, simulation) |
|---|---|
| RFID with 5 real cards · TFT · boot/reset keeps GPIO12 LOW · relay bench test (click + LED on command, OFF at boot and on reset) · voltage calibration ±1 % (with mains, Nov 17) · grid-loss detection while idle · "No AC" without mains (serial, TFT, app) · sensor-unplug faults · AI-origin block on the device | Coil interlock, 30 s anti-chatter, 24 h limit, noise filter, house CT, Digital Twin, AI safety, full backend ↔ app chain with a simulated wallbox |

**Not yet done:** anything with mains through the contactor, any load, any car; current calibration with a known load;
reducing the sensor noise (adapter ripple + ground loop).

---

## 8. Limitations (say them before you are asked)
- Not a certified EVSE; software supervision is not a protective device.
- No control pilot → cannot set the car's current or read its battery.
- No contactor auxiliary contact → the "closed" state is inferred.
- The E-stop is not seen by the ESP32.
- Load management needs a second current clamp on the house main (prepared, not fitted).
- Sensor noise from the 5 V adapter and ground loops must be fixed before calibration and mains tests.

## 9. Glossary
| Term | Meaning |
|---|---|
| RMS | the "effective" value of an AC quantity (230 V RMS) |
| Contactor | heavy-duty relay that switches the charging current |
| Coil | the electromagnet inside the contactor/relay |
| Telemetry | periodic status data sent by the device |
| Backend | server program between the app and the device |
| Digital Twin | deterministic computer model used to predict a charging session |
| LLM / tool calling | language model that answers by calling predefined functions |
| Provenance | where a number came from (measured, simulated, user input) |
| Interlock | a condition that must be true before something may switch on |
| Mode 2 | portable EV charging cable with built-in protection |
