"""Hand-written content for docs/DEFENSE_GUIDE.md (why + likely examiner questions).
"What it does" is NOT written here: gen_defense_guide.py extracts it from each file's own
header comment, so it cannot drift from the code. Keep answers short and factual.
"""

INTRO = r"""
# SMARTCHARGE — Defense Guide

How to use: every code file of the project is listed below with **what it does** (taken from the file's own
header comment), **why it is designed that way**, and **questions an examiner is likely to ask** with short
answers. Safety- and AI-critical files have their own questions; UI widgets, generated files and tests are
answered per folder. Numbers quoted here are from the project's own tests and bench logs (2026-11-26/27).

## The five design decisions you must be able to defend

| Decision | One-line defense |
|---|---|
| **The relay switches only the contactor coil**, never EV current | A 5 V relay module is rated for a few amps; the 25 A charging current goes through the contactor's main poles, protected by the C25 MCB, 30 mA Type-A RCCB and the VA-Protector. |
| **The ESP32 is the only authority that can energize the coil** | App, cloud and AI only *request*; the firmware re-validates every command (RFID authorization, interlocks, minimum OFF time). Remote commands can never START (needs a card tap). |
| **Fail-safe defaults** | GPIO12 has a 10 kΩ pull-down and is driven LOW first thing at boot; any reset releases the coil in hardware; the default build holds GPIO12 LOW permanently (`RELAY_HW_DISABLED=1`); relay-live builds need a signed hardware checklist to compile. |
| **Never fabricate data** | A missing/invalid reading is `null` (shown "—"), never 0; simulated values are labelled SIMULATED; the AI reply carries backend-computed provenance; the wallbox cannot know the car's battery %. |
| **AI is advisory only** | The model plans and explains with validated tools; it may propose STOP/PAUSE, which the user approves and the ESP32 checks again. It can never START, RESUME or touch GPIO. |

## Questions that come up for every project like this

**Q: Is this a certified EVSE?** — No. It is a research prototype in front of a Mode-2 charger. Software supervision
is not a certified protective function; the MCB, RCCB and VA-Protector are the protection.

**Q: Why no control pilot (IEC 61851)?** — The wallbox feeds a Mode-2 portable charger, which already does the
vehicle-side signalling and residual-current protection. The wallbox adds authorization, metering, scheduling and
supervision. Consequence: it cannot set the car's current or read the battery.

**Q: What happens if Wi-Fi or the backend fails while charging?** — Nothing physical: a locally card-authorized
session continues; remote START/RESUME/config are rejected `OFFLINE`; STOP is always accepted; data is buffered
and synced on reconnect (`core/CommLink.h`, 36 host checks).

**Q: What was actually verified on hardware?** — RFID (5/5 cards), TFT, voltage calibration (±1 %, 5/5), boot/reset
behaviour of GPIO12, the relay chain (2026-11-27 bench test: clicks and LED follow ON/OFF/5-cycle, OFF at boot and
on reset), mains-loss detection while idle, sensor fault detection. **Not yet:** the contactor coil, any load,
any vehicle. Current-sensor noise is still ~24 mV RMS (target 4 mV).

## Beginner chapter: backend, Digital Twin and AI in plain words

**Backend.** A program on a server (for the defense: on the laptop, started by `start_demo.bat`) that the ESP32
and the phone both talk to over HTTP/JSON. The ESP32 sends its status every few seconds (*telemetry*) and asks
"any commands for me?"; the app reads the latest status and may send STOP/PAUSE. The backend stores devices,
pairings, commands and history in a database (a JSON file on the laptop in demo mode). The ESP32 only makes
*outgoing* requests, so it never has to be reachable from the internet. Plain `http://` is accepted only to a
private LAN address (10.x, 172.16-31.x, 192.168.x); anything on the internet must be HTTPS (`net/LanUrl.h`).

**Pairing.** The wallbox shows an 8-digit code (valid 10 min); the app sends it once and receives a token that
only works for that wallbox. Wrong guesses are rate-limited.

**Digital Twin.** A deterministic model of a charging session, not machine learning. Inputs: battery size and
current % (typed by the user — the wallbox cannot read the car), target %, current setting, voltage, efficiency,
tariff, deadline. Energy at the wall = capacity x (target - current) / efficiency; time = energy / (V x I);
cost = energy x tariff bands. Example: 60 kWh, 20 -> 80 %, 90 % -> 40 kWh; at 3.7 kW about 10.8 h. Same engine in
backend (JS) and app (Dart), checked against the same test vectors; results are always labelled SIMULATED.

**AI assistant.** A language model (Gemini by default, key only from an environment variable) that can only call
backend *tools*: status, history, Twin simulation, propose STOP/PAUSE. The backend validates and logs every tool
call and computes the "Data used" chips (measured / uncalibrated / SIMULATED / your input) from the tools that
really ran. It can never START or RESUME (refused by backend and ESP32). Without a key or internet the backend
starts with "AI OFFLINE" and the app answers with the clearly marked Offline AI (rules + Twin).

**Edge AI.** A 4-cluster K-means anomaly model on the ESP32 (C version matches Python 2845/2845 frames). Advisory
only: it can warn, never switch.

**Q: Why run the backend on the laptop for the demo?** — No dependence on venue internet; the same code as the
Neon deployment, with the database in a local file. **Q: Is plain HTTP a security problem?** — Only allowed to a
private LAN address in the demo; internet traffic uses HTTPS with a pinned root CA list.
"""

# Section definitions: (title, path prefixes, folder "why", folder Q&A)
SECTIONS = [
    ("1. ESP32 firmware — entry point and configuration", ["firmware/smartcharge_wallbox/smartcharge_wallbox.ino", "firmware/smartcharge_wallbox/src/config.h", "firmware/smartcharge_wallbox/src/types.h"],
     "Arduino-ESP32 sketch: `setup()`/`loop()` wire the hardware abstraction, metering, controller, network and UI. All build options live in one header so a build profile is one set of `-D` flags.",
     [("Why Arduino and not ESP-IDF directly?", "Arduino-ESP32 3.3 is ESP-IDF underneath (FreeRTOS tasks, esp_timer, NVS are used directly); it gave the vendored libraries (AsyncWebServer, MFRC522, ArduinoJson) and a reproducible `arduino-cli` build."),
      ("Why `min_spiffs` partitions?", "The image (~1.39 MB) no longer fits the default 1.25 MB app slot; min_spiffs gives 1.875 MB and keeps NVS at the same address, so cards and calibration survive a flash (verified 2026-11-26: 93/93 NVS entries identical).")]),
    ("2. Firmware — core logic (pure C++, host-tested)", ["firmware/smartcharge_wallbox/src/core/"],
     "Everything that decides something is plain C++ without Arduino calls, so it runs in host unit tests with the PC's g++ (`firmware/test`, 15 suites).",
     [("Why separate pure logic from hardware code?", "So safety rules (relay policy, interlock, authorization, timers) are tested on a PC in seconds, deterministically, including millis() wrap-around — no hardware needed."),
      ("How do you avoid timer overflow bugs?", "All ages are computed as `(uint32_t)(now - then)`, which is correct across the 49.7-day millis() wrap; tested in `test_coil_interlock` ('millis() wrap-around').")]),
    ("3. Firmware — hardware abstraction (HAL)", ["firmware/smartcharge_wallbox/src/hal/"],
     "Interfaces (`Interfaces.h`) separate the controller from real or simulated hardware; only the HAL touches GPIO/ADC/SPI.",
     [("How can the same controller run with simulated and real hardware?", "It only sees the interfaces VoltageSensor, CurrentSensor, ContactorController, RfidReader; the build chooses the implementation."),
      ("Which code can switch GPIO12?", "Only `hal/RelayController.h` — enforced by a source check in `test_build_profiles`.")]),
    ("4. Firmware — metering", ["firmware/smartcharge_wallbox/src/metering/"],
     "A 4 kHz sampling task (800 samples = 200 ms = 10 mains cycles per window) on core 0; RMS, active power P = mean(v·i), PF and frequency per window; per-channel validity.",
     [("Why compute P = mean(v·i) instead of Vrms·Irms?", "mean(v·i) is the true active power including phase shift; Vrms·Irms is apparent power. PF = P/S."),
      ("Why 4 kHz?", "80 samples per 50 Hz cycle — enough for RMS of a mains waveform with harmonics, while leaving CPU for Wi-Fi; ADC1 is used because ADC2 is unavailable with Wi-Fi."),
      ("How is noise handled?", "Per-window DC removal, 5-point median despike, median of 3 windows, a persistence rule, a configurable cut-off; optionally (CT_NOISE_FILTER) whole-cycle RMS, boot auto-zero, quadrature noise subtraction and a deadband reported as BELOW_NOISE_FLOOR.")]),
    ("5. Firmware — network and protocol", ["firmware/smartcharge_wallbox/src/net/"],
     "Protocol v1 (JSON) is shared by WebSocket, HTTP, serial and the cloud link; every path calls the same `handleCommand`, so validation is identical everywhere.",
     [("Can a remote user start charging?", "No. START needs the authId issued at a local RFID grant (single use, 60 s). Cloud/app commands are additionally rejected while the link is OFFLINE, and `ai-` commands may only STOP/PAUSE."),
      ("Why HTTPS polling for the cloud and not MQTT?", "Outbound HTTPS works behind any home NAT without port forwarding and reuses the same JSON protocol; the device secret is in NVS, never in source.")]),
    ("6. Firmware — edge AI anomaly detector", ["firmware/smartcharge_wallbox/src/anomaly/"],
     "A K-means model (k = 4) plus rules, exported from Python, runs in its own task as an ADVISORY detector; it has no GPIO access and `ANOMALY_AUTO_PAUSE` is 0.",
     [("Why is the anomaly AI only advisory?", "It was trained on public + synthetic + modelled data, not on this box's faults; a false positive must never switch the contactor. It can at most request a pause through the normal state machine (disabled by default)."),
      ("Did you verify the C port?", "Yes: 2845/2845 frames identical between the C implementation and the Python reference (`test_anomaly`).")]),
    ("7. Firmware — simulation and display", ["firmware/smartcharge_wallbox/src/sim/", "firmware/smartcharge_wallbox/src/ui/", "firmware/smartcharge_wallbox/src/util/"],
     "The simulated plant lets the full stack run without mains (CI, demos); it is compiled out of every relay-live build. The TFT UI is a read-only observer of the controller.",
     [("Can simulation ever drive the relay?", "No: relay-live builds refuse to compile with simulated RFID or meter, the simulation hooks are null, `meter test` and `house sim` are compiled out/refused, and the coil interlock blocks on any active simulation override.")]),
    ("8. Firmware host tests", ["firmware/test/"],
     "Each suite compiles a header-only module with g++ and checks it; `run_all.sh` runs all of them (exit 0 only if all pass).",
     [("Why not PlatformIO unit tests?", "Plain g++ needs no toolchain install and runs the same in the working tree and the GitHub layout."),
      ("What do the tests NOT prove?", "Anything electrical: timing on the real chip, ADC noise, relay contacts, coil inrush. Those are in HARDWARE_TEST_PROCEDURE.md.")]),
    ("9. Bench tools (Python, serial)", ["firmware/tools/"],
     "Scripts that talk to the ESP32 console over USB: bench tests, provisioning, calibration, noise capture and soak logging. The new ones never flash and never switch the relay; calibration writes only after you type 'yes'.",
     [("How do you know the scripts parse correctly?", "Their parsers are unit-tested on real console output captured from the device (`tools/tests`, sanitized fixtures).")]),
    ("10. Relay bench-test sketch", ["firmware/relay_bench_test/"],
     "A separate minimal firmware to prove the GPIO12 → BC547 → relay chain at low voltage.",
     [("What did it prove?", "2026-11-27, mains and coil disconnected: GPIO12 = 0 at boot; relay click + LED on ON/OFF and on all 5 cycles; 30 s auto-OFF works; the relay drops on reset (owner observation + serial).")]),
    ("11. Backend (Node.js, Neon serverless + Postgres)", ["cloud/index.mjs", "cloud/lib/", "cloud/api/", "cloud/scripts/"],
     "A stateless HTTPS relay between the app and the wallbox plus Mission Control (missions, Digital Twin, diagnosis, AI agent). Every handler validates input, scopes data to the paired device and writes an audit record.",
     [("Where are the API keys?", "Only in the function's environment (GEMINI_API_KEY / ANTHROPIC_API_KEY). Never in the app, the ESP32, source code or responses (tested)."),
      ("Why a relay backend at all?", "Remote access without exposing the ESP32 to the internet: the wallbox only makes outbound HTTPS requests."),
      ("How do you test it without a database?", "pg-mem (in-memory Postgres) from schema.sql + migrations; 112 tests; `scripts/e2e_demo.mjs` runs the whole chain with a simulated wallbox (17/17).")]),
    ("12. Backend tests", ["cloud/test/"],
     "node:test suites with pg-mem and a scripted fake model client (no network, no key).",
     [("Do the AI tests call a real model?", "No — mock clients only, so results are deterministic; a real-model check exists separately (`npm run test:gemini-live`, opt-in).")]),
    ("13. Flutter app — entry, core, models, domain", ["smartcharge/lib/main.dart", "smartcharge/lib/app.dart", "smartcharge/lib/core/", "smartcharge/lib/models/", "smartcharge/lib/domain/", "smartcharge/lib/l10n/"],
     "Typed models mirror protocol v1; `domain/` holds the shared deterministic math and Dart ports of the firmware's load-management and undervoltage rules; `core/di/app_scope.dart` is the only place that knows concrete services.",
     [("Why port firmware rules to Dart?", "So the Simulator and Twin behave like the real wallbox; the ports share golden test vectors with the firmware/backend."),
      ("How does the app show a value it does not have?", "As '—' (null), never 0; models keep nullable fields (e.g. `gridMeasured`, `energyMeasured`, `SensorStatus.notInstalled`).")]),
    ("14. Flutter app — services (real wallbox, cloud, simulator)", ["smartcharge/lib/services/"],
     "One `WallboxService` contract with three implementations: ESP32 over local Wi-Fi (WebSocket, HTTP fallback), the cloud relay, and a physics-based mock.",
     [("Can a simulator command reach the real wallbox?", "No: commands carry an origin (SIM / REAL); the physical command gate refuses SIM-origin commands (`SIM_ORIGIN_REJECTED`), and lib/simulator may not import the ESP32/cloud services."),
      ("Why WebSocket plus HTTP fallback?", "WebSocket gives 2 Hz push telemetry; HTTP polling works when a phone/network blocks WebSockets. Same JSON either way.")]),
    ("15. Flutter app — state", ["smartcharge/lib/state/"],
     "ChangeNotifier state objects between services and screens: the wallbox controller, Mission Control client, planner, cost tracker, settings.",
     [("Who computes the cost?", "`cost_tracker.dart` from measured energy and the versioned Egyptian tariff; sessions whose energy was not measured are excluded (never billed as 0 kWh).")]),
    ("16. Flutter app — AI, assistant, Digital Twin, simulator", ["smartcharge/lib/ai/", "smartcharge/lib/assistant/", "smartcharge/lib/twin/", "smartcharge/lib/simulator/", "smartcharge/lib/comparison/", "smartcharge/lib/demo/"],
     "The AI turns words into structured, validated goals; every number comes from the deterministic Digital Twin; plans run only in the virtual Simulator. Offline AI answers when Gemini is unavailable, with a source badge on every answer.",
     [("What if the model invents a number?", "Assistant: numbers not present in the user's message are dropped and asked about; agent: tools are the only data source, evidence/provenance is computed by the backend, and battery-% claims are corrected."),
      ("Is the Twin a machine-learning model?", "No — a deterministic physical/energy model (`twin_engine.dart` is a faithful port of `cloud/lib/twin.js` with shared golden vectors)."),
      ("How is the Simulator kept separate?", "Own clock and engine, commands stamped SIM, labelled SIMULATED everywhere, import rule enforced in lib/simulator.")]),
    ("17. Flutter app — Egypt tariff, forecast, edge AI views", ["smartcharge/lib/egypt/", "smartcharge/lib/forecast/", "smartcharge/lib/edge_ai/"],
     "Egyptian tiered tariff (versioned; Aug 2026 values marked approximate), bill check and 'cliff' analysis, monthly forecast ported from the Python models (generated files are not edited by hand).",
     [("Why a 'cliff' warning?", "Egyptian residential billing re-prices the whole month when a segment boundary is crossed (e.g. 650 kWh), so one EV session can change the whole bill."),
      ("Are the forecasts measured?", "No — trained on public (UCI) and modelled Egyptian data, labelled ≈ Approx.; one real bill calibrates a scale factor.")]),
    ("18. Flutter app — screens and widgets", ["smartcharge/lib/screens/", "smartcharge/lib/widgets/"],
     "Presentation only: screens read state objects and render; they never compute physics or decide safety. Arabic default + English, light/dark, phone/tablet.",
     [("Where is business logic in the UI?", "Nowhere by design — numbers come from state/twin/domain; widgets show data quality labels (LIVE, SIMULATED, UNCALIBRATED, ≈ Approx.)."),
      ("Accessibility?", "Semantics labels on live values, a dash instead of zero for unavailable values, grid loss stated in words not only colour (widget tests).")]),
    ("19. Flutter tests", ["smartcharge/test/"],
     "Unit and widget tests (368 passing, 2 skipped) plus `e2e_backend_test.dart`, which drives the app's real HTTP client against the local backend.",
     [("What does the e2e test prove?", "Pairing, live telemetry decoding (SIMULATED label kept), Mission Control, AI evidence and the refusal to resume, over real HTTP (2026-11-27: passed; fails with 'connection refused' when no server runs).")]),
    ("20. Edge AI (Python training and evaluation)", ["edge_ai/"],
     "Training/evaluation of the anomaly detector and forecasts; exporters generate the C header and Dart files; pytest checks (70 passed).",
     [("Why K-means?", "Small, explainable, runs in a few hundred microseconds on the ESP32 (measured stepUs ≈ 330 µs), and needs no labelled fault data from this box."),
      ("What data was used?", "Public (UCI household power, Open-Meteo), synthetic fault clips and a modelled Egyptian household load; all labelled as such in the model metadata.")]),
]

# Per-file "why" + questions (paths relative to D:/app)
F = {}


def f(path, why, *qa):
    F[path] = (why, list(qa))


FW = "firmware/smartcharge_wallbox/"
f(FW + "smartcharge_wallbox.ino",
  "Composition root of the firmware: chooses real or simulated parts per build flag, starts the tasks, and calls `relay.service()` every loop iteration (the coil heartbeat).",
  ("What is the first thing setup() does?", "`relay.begin()`: GPIO12 latched LOW, then output, then LOW — before Serial, Wi-Fi or anything else."),
  ("What if loop() hangs?", "The esp_timer guard drops the coil after 2 s without a heartbeat; the loop watchdog resets the chip after ~5 s; on reset the 10 kΩ pull-down holds GPIO12 LOW."))
f(FW + "src/config.h",
  "Single source of build options and constants; static_assert/#error make unsafe combinations impossible to compile.",
  ("How do you prevent someone from enabling the relay by accident?", "RELAY_HW_DISABLED=1 is the default; =0 only compiles with DEMO_MODE (approved demo) or MAINS_COMMISSIONED + HW_CHECKLIST_SIGNED=1; relay-live builds must use the real meter and real RFID (`test_build_profiles`, 26 checks)."),
  ("Why 30 s minimum ON/OFF?", "Contactor anti-chatter (owner requirement 30–60 s); protective OFFs are never delayed."))
f(FW + "src/types.h", "Shared enums with stable wire names (states, faults, rejects) so the app and backend can match strings exactly.",
  ("What happens with an unknown fault name in the app?", "It is ignored safely (unknown wire values map to 'unknown'), never crashes the decoder."))
f(FW + "src/core/WallboxController.h", "The single state machine and authority for charging decisions.",
  ("Which states exist?", "IDLE, AUTH_REQUIRED, AUTHENTICATING, READY, CHARGING, PAUSED, COMPLETED, FAULT, GRID_OFF."),
  ("Why one controller instead of logic spread over handlers?", "One place decides; every input path (RFID, app, cloud, serial, AI) calls the same methods under one lock."))
f(FW + "src/core/WallboxController.cpp", "Implements authorization, START/STOP/PAUSE/RESUME, supervision (overcurrent, voltage, stale data, contactor feedback, welded contactor), load management, undervoltage and sessions.",
  ("What happens on grid loss?", "After 2 windows without voltage the session ends (GRID_LOSS), the coil logic goes OFF, authorization is cleared; on return the box goes IDLE and never restarts by itself."),
  ("How is a welded contactor detected without an auxiliary contact?", "Current > 4 A (≥ 2× the cut-off) for 5 s while the contactor is commanded OPEN → latched CONTACTOR_WELDED; response: open the RCCB."))
f(FW + "src/core/RelayLogic.h", "What the controller asked for: ON only after an authorized START, refused within the minimum OFF time or while a fault is active.",
  ("What prevents chatter after a reset loop?", "The minimum OFF time also counts from boot, so a resetting board can never switch the relay on."))
f(FW + "src/core/CoilInterlock.h", "Independent permit for the coil output: faults, loop heartbeat, fresh valid measurement, grid at turn-on, no simulation, max ON time — any block is latched until the logic goes OFF.",
  ("Why latch?", "So a recovered condition can never re-energize the coil on its own; the controller sees a feedback mismatch and ends the session."),
  ("Why also check freshness of measurements?", "Without fresh data overcurrent, grid loss and welded detection would be blind; energizing blind is not allowed."))
f(FW + "src/core/CommandOrigin.h", "Defense in depth for the AI: commands with an `ai-` ID may only STOP/PAUSE/GET.",
  ("The backend already refuses RESUME — why check again on the ESP32?", "The ESP32 is the final authority; a backend bug or compromise must not be able to energize the coil. Verified on the device (2026-11-26: `ai-` RESUME → NOT_AUTHORIZED)."))
f(FW + "src/core/SwitchTiming.h", "Anti-chatter timing: 30 s min OFF before any ON (START rejected MIN_SWITCH_INTERVAL), 30 s min ON before a load-management pause.",
  ("Does min ON delay a STOP?", "No. Only automatic, non-protective OFFs (load management) wait; STOP, faults, grid loss, undervoltage and the interlock switch off at once."))
f(FW + "src/core/StartGuard.h", "Binds START to the RFID grant (single-use authId, 60 s) and rejects replayed command IDs.",
  ("Can someone replay a captured START?", "No: the authId is consumed on first use and the command ID cache rejects duplicates."))
f(FW + "src/core/CommLink.h", "Communication-loss policy (owner decision): keep charging locally, reject remote control while OFFLINE/RECONNECTED, buffer and sync data.",
  ("Why not stop charging when the network drops?", "The session was authorized locally by card; stopping it because Wi-Fi blinked would be unreliable and unexpected. STOP remains possible by card and is always accepted remotely."))
f(FW + "src/core/LoadManager.h", "House-load management with hysteresis (pause above the limit, resume below limit − 20 A for 60 s, ≥ 120 s between switches).",
  ("Does it work today?", "The logic is host-tested but inactive: no house CT is fitted (HOUSE_CT_INSTALLED=0) and no house value is ever invented."))
f(FW + "src/core/UndervoltagePolicy.h", "Pause below 195 V for 10 s, resume at ≥ 200 V for 30 s, always above the VA-Protector's 190 V trip.",
  ("Why pause and not fault?", "Low voltage is a supply condition, not a wallbox defect; the session resumes automatically through the common resume path."))
f(FW + "src/core/WeldedDetector.h", "Pure rule for 'current while commanded open'.",
  ("Could noise trigger it?", "Yes — it happened on 2026-11-26 after a CT replug (6–8 A noise). That is why the CT wiring noise must be fixed and why CT_NOISE_FILTER exists."))
f(FW + "src/core/AutoResume.h", "The single automatic-resume gate (load management and undervoltage).", ("Can auto-resume skip safety checks?", "No — it requires all causes cleared, preconditions OK and the minimum switch interval."))
f(FW + "src/core/CardDirectory.h", "Authorized RFID cards in NVS with labels.", ("Are card UIDs secret?", "UIDs are identifiers, not credentials; MFRC522 UID cards can be cloned — acceptable for a home prototype, documented as a limitation."))
f(FW + "src/core/CardDirectory.cpp", "Implementation (NVS persistence).")
f(FW + "src/core/Elapsed.h", "Overflow-safe elapsed-time helper.")
f(FW + "src/core/Records.h", "Session/event record structs kept in RAM rings.")
f(FW + "src/hal/RelayController.h", "The ONLY writer of GPIO12; combines RelayLogic and CoilInterlock; runs the independent esp_timer guard under a spinlock.",
  ("Why a timer guard in addition to the watchdog?", "The watchdog reacts after ~5 s and resets everything; the guard drops only the coil after 2 s, in a different task."))
f(FW + "src/hal/RelayContactor.h", "ContactorController on top of the relay: feedback simulated (default build) or inferred from the coil output (relay-live builds).",
  ("Without an auxiliary contact, how do you know the contactor closed?", "You don't directly; it is inferred from the coil output and cross-checked with current (welded detection). An auxiliary contact is a recommended upgrade."))
f(FW + "src/hal/AdcSensors.h", "Real ZMPT101B / SCT-013 drivers with pin statistics and guarded calibration.", ("How is calibration protected?", "`cal` refuses clipped, flat, off-centre or too-small signals and implausible factors."))
f(FW + "src/hal/Mfrc522RfidReader.h", "MFRC522 driver in its own task with debounce, health checks and recovery.", ("What if the reader dies?", "Health check fails → RFID_READER fault; no new authorization; a running session is not affected."))
f(FW + "src/metering/MeasurementEngine.h", "4 kHz sampling task, per-channel validity, filters, optional CT noise floor.", ("Why on core 0 at low priority?", "Wi-Fi preempts it; windows with sampling gaps > 10 ms are discarded instead of producing wrong RMS."))
f(FW + "src/metering/CtNoiseFloor.h", "CT noise handling behind CT_NOISE_FILTER: whole-cycle RMS, boot auto-zero, quadrature subtraction, deadband.",
  ("Why sqrt(I² − n²)?", "Uncorrelated noise adds in power: I_meas² = I_true² + I_noise². Tested: 10 A under 2.4 A noise recovered within 1 % over 20 windows."),
  ("Doesn't the deadband hide real current?", "Yes, below max(cut-off, 1.5 × noise) ≈ 3.6 A today — reported as BELOW_NOISE_FLOOR, never as a measured value; EV charging is 6–20 A. Fixing wiring is the real cure."))
f(FW + "src/metering/ChannelValidity.h", "Per-channel validity rules: a bad current channel never hides the voltage and vice versa.", ("Why NO_AC instead of 0 V?", "A flat voltage at the bias midpoint is a valid 'no supply' reading; a flat signal at a rail means a disconnected sensor (fault)."))
f(FW + "src/metering/PowerCalculator.h", "RMS, active power, PF, frequency per window with time-weighted samples.", ("How is frequency measured?", "Rising zero crossings with hysteresis and linear interpolation on the real sample timestamps."))
f(FW + "src/net/Protocol.h", "Protocol v1 frames and the single command dispatcher.", ("Is the protocol versioned?", "Yes, `v: 1` in every frame; additive fields only, unknown fields ignored by the app."))
f(FW + "src/net/ApiServer.h", "WebSocket + REST server on port 80 (local network).", ("Is the local API authenticated?", "It is reachable only on the wallbox's network; control still needs the RFID-bound authId to START. Hardening (local auth) is future work."))
f(FW + "src/net/CloudLink.h", "Outbound HTTPS sync with the backend (telemetry up, commands down, acks).", ("How is the device authenticated?", "Device ID + a 64-hex secret stored in NVS; the backend stores only its SHA-256."))
f(FW + "src/net/SerialConsole.h", "USB serial console for bench work (status, cal, cards, Wi-Fi provisioning).", ("Can the console start charging?", "It goes through the same handleCommand; START still needs a valid card grant."))
f(FW + "src/net/WifiManager.h", "STA with fallback access point.", ("Where is the Wi-Fi password?", "Only in NVS, typed by the user via the provisioning tool; the AP password in the public repo is redacted."))
f(FW + "src/net/SimulationHooks.h", "Test hooks exposed only in simulated builds.", ("Are these in the production build?", "No — the pointer is null in every relay-live build."))

for p in ["cloud/lib/agent/agent.js"]:
    f(p, "Provider-neutral tool-using loop; the model plans, tools fetch facts, the backend owns every physical decision.",
      ("What stops the model from acting?", "Its text is never parsed for actions; tools are validated server-side; the only physical tool creates a STOP/PAUSE proposal that the user approves and the ESP32 re-checks."),
      ("How is cost/abuse limited?", "8 iterations, 75 s deadline, 30 runs per hour per wallbox, audit log of every run."))
f("cloud/lib/agent/tools.js", "Tool catalogue with JSON schemas and kinds READ / SIMULATE / MISSION / PHYSICAL_REQUEST.", ("Can a tool target another wallbox?", "No: tools only receive the device ID bound to the caller's app token."))
f("cloud/lib/agent/evidence.js", "Deterministic provenance for each reply and the battery-% claim guard.", ("Why not trust the prompt?", "A prompt is a request, not a guarantee; the evidence is computed from the tools that actually ran and is shown as chips in the app."))
f("cloud/lib/agent/schema.js", "Minimal JSON-schema validator for model arguments.", ("Why validate model output?", "Model output is untrusted input like any user input."))
f("cloud/lib/agent/gemini.js", "Gemini adapter (default provider) with error classification.", ("What if Gemini is down?", "Classified error, nothing executed; the app falls back to the Offline AI with a source badge."))
f("cloud/lib/agent/anthropic.js", "Anthropic adapter (optional provider).")
f("cloud/lib/mission_control.js", "Missions, simulations, diagnosis, action proposals and the agent endpoint.", ("What are AGENT_ACTIONS_MODE values?", "disabled / simulate (default: approved proposals are NOT sent) / live (sent through the command queue, rate-limited)."))
f("cloud/lib/core.js", "Device registration, sync, pairing, app state and commands.", ("How is pairing secured?", "8-digit code shown by the wallbox, short-lived, rate-limited per IP; the app receives a bearer token."))
f("cloud/lib/telemetry.js", "Telemetry freshness (LIVE/STALE/OFFLINE) and provenance (REAL/UNVERIFIED/SIMULATED).", ("When is a measurement 'UNVERIFIED'?", "When the current channel has no reference calibration (nominal CT scale)."))
f("cloud/lib/twin.js", "Deterministic Digital Twin strategies (NOW, WINDOW, CHEAPEST).", ("Is it optimal?", "It states its recommendation objective; it does not claim optimality."))
f("cloud/lib/diagnosis.js", "Rule-based diagnosis with classifications, never 'healthy'.", ("Why never 'healthy'?", "Software data cannot prove a sensor or contactor is physically healthy."))
f("cloud/scripts/local_server.mjs", "Local demo/dev server with in-memory DB and an optional scripted model.", ("Is the fake model used in production?", "No — only when explicitly started with --fake-model locally."))
f("cloud/scripts/e2e_demo.mjs", "Scripted end-to-end check with a simulated wallbox that applies the firmware's AI-origin rule.", ("Result?", "17/17 steps passed (2026-11-27)."))

for p, w in [("smartcharge/lib/services/physical/command_gate.dart", "Refuses SIM-origin commands on the physical path."),
             ("smartcharge/lib/services/esp32/esp32_codec.dart", "Decodes protocol v1 into typed models; missing values stay null."),
             ("smartcharge/lib/services/cloud/remote_wallbox_service.dart", "Wallbox through the cloud relay (state polling, command + ack)."),
             ("smartcharge/lib/state/mission_control.dart", "Mission Control client incl. AI evidence chips."),
             ("smartcharge/lib/simulator/virtual_wallbox.dart", "Deterministic virtual wallbox with its own clock and SIM-stamped commands."),
             ("smartcharge/lib/ai/offline_ai.dart", "On-device fallback answers built from computed data only.")]:
    F[p] = (w, [])

WHAT_OVERRIDES = {
    "firmware/smartcharge_wallbox/src/core/Records.h": "Structs for session and event records (RAM ring buffers) used by the controller and the protocol.",
    "smartcharge/lib/core/theme/app_theme.dart": "Material theme (light/dark) built from the palette and typography tokens.",
    "smartcharge/lib/models/models.dart": "Barrel file exporting all model classes.",
    "smartcharge/lib/services/cloud/cloud.dart": "Barrel file: exports the cloud HTTP client (dart:io or stub) and the remote wallbox service.",
    "smartcharge/lib/services/esp32/transports.dart": "Conditional import selecting the WebSocket transport (dart:io) or the stub (web).",
    "edge_ai/tests/conftest.py": "pytest configuration (paths, shared fixtures) for the edge-AI tests.",
}
for name in ["app/command", "app/pair", "app/state", "device/pair-code", "device/register", "device/sync", "health"]:
    WHAT_OVERRIDES[f"cloud/api/{name}.js"] = f"Vercel route `/api/{name}` (alternative deployment): forwards to the shared core API (same logic as the Neon function)."

f(FW + "src/net/LanUrl.h", "Classifies a backend URL: https (any host), http to a private LAN IPv4 (laptop demo), else refused.", ("Why allow http at all?", "For the laptop demo backend on the local Wi-Fi only; host-tested (test_lan_url, 17 checks) so a public http:// URL is always refused."))
f(FW + "src/core/GridPresence.h", "Mains-presence rule: >=150 V, clean 50 Hz zero crossings, sine-like crest factor; otherwise 'No AC', 0 V.", ("Why was it needed?", "Adapter ripple (100 Hz) x the calibration factor showed ~120 V with no mains; measured and fixed in fw 1.7.1."))
f("cloud/scripts/demo_server.mjs", "Laptop demo backend: listens on the LAN (port 8787), keeps data in demo_data/demo_db.json, AI key from env, prints the laptop IP.", ("What if there is no internet?", "It starts with 'AI OFFLINE'; pairing, telemetry, history and commands work fully offline."))
f("firmware/tools/provision_demo.py", "Points the ESP32 (USB serial) at the laptop backend and requests a pairing code; asks before replacing the cloud setting.", ("Does it touch the relay?", "No — it only sends `cloud provision` and `cloud pair` console commands."))
