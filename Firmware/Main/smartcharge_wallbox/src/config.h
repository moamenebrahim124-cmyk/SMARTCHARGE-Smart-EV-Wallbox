#pragma once
// SmartCharge wallbox firmware — build configuration.
//
// SAFETY: no contactor auxiliary contact is fitted, so contactor feedback is
// SIMULATED (default build) or INFERRED from the relay output (relay-live
// builds). Measurement is real (METER_BACKEND=METER_ADC) unless built with the
// simulated meter. The relay is hard-disabled by default (RELAY_HW_DISABLED=1,
// GPIO12 always LOW). See docs/RELAY_CONTACTOR_COMMISSIONING.md.

#include <stdint.h>

#define FW_VERSION        "1.8.0"  // 2026-11-28: SMARTCHARGE v1.8.0 - no-load contactor test profile (NO charging claim), sensor fault -> coil OFF <= 2 s, OFF-only serial self-tests, statistical CT noise gate with hysteresis. 1.7.4: quiet bus - RFID/TFT only between CT sampling windows, RFID field only while polling. 1.7.3: raw ADC window diagnostics (`meter raw i`, /api/v1/diag/raw). 1.7.2: cloud link may use http:// to a private-LAN demo backend (1.7.1: no false voltage without mains)
#define FW_BUILD          __DATE__ " " __TIME__
#define FW_PRODUCT        "SMARTCHARGE v" FW_VERSION
#define PROTOCOL_VERSION  1

// Measurement + contactor source ("SIMULATED" | "REAL").
// Real sensors are selected with METER_BACKEND=METER_ADC (hal/AdcSensors.h); the relay with
// RELAY_HW_DISABLED=0 (hal/RelayController.h). Contactor feedback / power path stay simulated (no aux contact).
#define HW_SIMULATED 1

// RFID backend, selectable independently of HW_SIMULATED:
//   RFID_MFRC522   — real MFRC522 reader on SPI (default for hardware builds)
//   RFID_SIMULATED — software cards via /api/rfid/simulate and serial `rfid ok|deny`
//                    (used by CI / tools/e2e_test.py; no reader needed)
// Override at build time, e.g. for the regression suite:
//   arduino-cli compile ... --build-property "compiler.cpp.extra_flags=-DRFID_BACKEND=0"
#define RFID_SIMULATED 0
#define RFID_MFRC522 1
#ifndef RFID_BACKEND
#define RFID_BACKEND RFID_MFRC522
#endif

// Measurement source, selectable independently of HW_SIMULATED (contactor,
// power path):
//   METER_SIMULATED — physical model (CI / e2e tests, no sensors needed)
//   METER_ADC       — real sensors on ADC1: SCT-013-100 100A/1V EV line (GPIO34),
//                     ZMPT101B voltage (GPIO35). There is NO house-main CT (see
//                     HOUSE_CT_INSTALLED below).
//                     Calibration from NVS "sensorcal" (sensor_test / `cal` console command).
//   e.g. --build-property "compiler.cpp.extra_flags=-DMETER_BACKEND=0"
#define METER_SIMULATED 0
#define METER_ADC 1
#ifndef METER_BACKEND
#define METER_BACKEND METER_ADC
#endif

// CT noise-floor handling (metering/CtNoiseFloor.h), real sensors only:
//   0 (default) — unchanged behaviour (per-window DC removal, 1.0 A cut-off + persistence).
//   1           — RMS over whole mains cycles; boot auto-zero of the CT offset and
//                 noise floor (first 20 windows, coil OFF); quadrature noise subtraction;
//                 values below max(cut-off, 1.5 x noise) reported BELOW_NOISE_FLOOR
//                 (0 A internally, telemetry currentA = null, never shown as measured).
// Wiring is still the real fix: target < 4 mV RMS pin noise (tools/noise_capture.py).
#ifndef CT_NOISE_FILTER
#if defined(DEMO_MODE) && DEMO_MODE
#define CT_NOISE_FILTER 1  // v1.8.0 no-load test build: "Below Noise Floor", never a bare 0.00 A
#else
#define CT_NOISE_FILTER 0
#endif
#endif

// Voltage sensor (ZMPT101B on GPIO35). Owner-confirmed 2026-11-26: the ZMPT101B
// IS installed and calibrated (reference factor 840.2, Delivery/21_Calibration_Report.md).
//   1 (default) — ZMPT101B fitted: voltage, grid presence (>= 150 V), power,
//                 energy, over/under-voltage policies and grid-loss detection active.
//   0           — no voltage sensor (bench boards): GPIO35 is not used: voltage, grid presence, power, PF,
//                 frequency, energy and the over/under-voltage policies are
//                 UNAVAILABLE (reported null, never fabricated from 230 V).
//                 Grid loss cannot be detected by the ESP32 (the contactor coil
//                 is mains-fed and drops out by itself; the VA-Protector trips).
//                 Supervision runs on the current channel only.
// Simulated-meter builds always simulate the voltage channel.
#ifndef VOLTAGE_SENSOR_INSTALLED
#define VOLTAGE_SENSOR_INSTALLED 1
#endif
#define VOLTAGE_MEASURED (METER_BACKEND == METER_SIMULATED || VOLTAGE_SENSOR_INSTALLED)

// ── Relay / contactor-coil build profiles ──────────────────────────────────
// GPIO12 drives (via BC547 + relay module) ONLY the coil of the AC contactor.
// Charging current flows through the contactor's main poles, NEVER through the
// relay. Three profiles; the DEFAULT is the safe one:
//
//   default               RELAY_HW_DISABLED=1  GPIO12 held LOW at all times. State machine
//                                              and relay logic run ("logic ON"); the coil is
//                                              never energized.
//   DEMO_MODE=1           RELAY_HW_DISABLED=0  (user-approved 2026-10-20, supervisor demo ONLY,
//                                              no load connected): 60 s auto-stop, 65 s hard limit.
//   MAINS_COMMISSIONED=1  RELAY_HW_DISABLED=0  normal charging. Requires HW_CHECKLIST_SIGNED=1:
//                                              every item of firmware/docs/RELAY_CONTACTOR_COMMISSIONING.md
//                                              measured and signed off. 24 h session limit (clean stop),
//                                              24 h + 2 min hard coil ON-time backstop.
//
// Every relay-live profile (RELAY_LIVE) also enforces, at compile time: real
// sensors (METER_ADC), the real MFRC522 reader, no simulation hooks (REST
// /api/*/simulate, serial sim commands, meter test injection, house sim); and at
// run time the coil interlock (core/CoilInterlock.h): blocking faults, loop
// heartbeat (independent esp_timer guard), fresh measurement, grid at turn-on,
// no simulation active, max ON time. Any of them drops the coil (latched).
#ifndef RELAY_HW_DISABLED
#define RELAY_HW_DISABLED 1
#endif
#ifndef DEMO_MODE
#define DEMO_MODE 0
#endif
#ifndef MAINS_COMMISSIONED
#define MAINS_COMMISSIONED 0
#endif
#define RELAY_LIVE (!RELAY_HW_DISABLED)

static_assert(!(DEMO_MODE && MAINS_COMMISSIONED), "DEMO_MODE and MAINS_COMMISSIONED are exclusive build profiles");
// The relay may only be enabled in the DEMO or the commissioned build.
static_assert(RELAY_HW_DISABLED || DEMO_MODE || MAINS_COMMISSIONED,
              "RELAY_HW_DISABLED=0 needs DEMO_MODE=1 (approved demo) or MAINS_COMMISSIONED=1 (signed hardware checklist)");
static_assert(!MAINS_COMMISSIONED || RELAY_LIVE, "MAINS_COMMISSIONED=1 requires RELAY_HW_DISABLED=0");
static_assert(!DEMO_MODE || METER_BACKEND == METER_ADC, "DEMO_MODE must use the real sensors (no simulation)");
static_assert(!RELAY_LIVE || METER_BACKEND == METER_ADC, "a relay-live build must use the real sensors (no simulated meter)");
#if RELAY_LIVE && RFID_BACKEND != RFID_MFRC522
#error "a relay-live build (DEMO_MODE / MAINS_COMMISSIONED) requires the real MFRC522 reader (no simulated cards)"
#endif
#if MAINS_COMMISSIONED && !(defined(HW_CHECKLIST_SIGNED) && HW_CHECKLIST_SIGNED == 1)
#error "MAINS_COMMISSIONED=1: complete and sign firmware/docs/RELAY_CONTACTOR_COMMISSIONING.md, then build with -DHW_CHECKLIST_SIGNED=1"
#endif

// House-main current sensor. User-confirmed 2026-10-27: the box has ONLY ONE
// current sensor (SCT-013-100 on the EV line, GPIO34); GPIO36 is unused.
//   0 (default) — GPIO36 is never read; house current/power are absent (never
//                 fabricated); load management cannot measure the house and is
//                 DISABLED: it neither blocks START nor pauses. The serial
//                 `house sim <A>` test override (simulation) still drives it.
//   1           — optional future second CT on GPIO36 (not installed).
#ifndef HOUSE_CT_INSTALLED
#define HOUSE_CT_INSTALLED 0
#endif

// Local TFT display (2.8" ILI9341 8-bit parallel shield, see hal/TftDisplayConfig.h).
//   1 = enabled (default), 0 = no display (e.g. bare-board CI)
#ifndef DISPLAY_TFT
#define DISPLAY_TFT 1
#endif

namespace cfg {

constexpr const char* kDefaultDeviceId   = "WB-001";
constexpr const char* kDefaultName       = "Garage Wallbox";
constexpr const char* kHostname          = "smartcharge-wb001";

// Fallback access point when no Wi-Fi credentials are stored / reachable.
constexpr const char* kApSsid            = "SmartCharge-WB001";
constexpr const char* kApPassword        = "<REDACTED>";   // dev only, WPA2 min 8 chars

// Electrical characteristics of the installation (must match app HardwareSpec).
constexpr float kNominalVoltage          = 230.0f;
constexpr float kNominalFrequency        = 50.0f;
constexpr float kProtectiveRatingA       = 25.0f;   // bticino FA811C25 C25 MCB + POTRIC PCH8-40/20 contactor
constexpr float kMinCurrentLimitA        = 6.0f;
constexpr float kMaxCurrentLimitA        = 25.0f;
constexpr float kDefaultCurrentLimitA    = 20.0f;

// Grid presence threshold on measured Vrms (ZMPT101B channel).
constexpr float kGridPresentVrms         = 150.0f;

// Sampling (identical for simulated and real sensors).
constexpr uint32_t kSampleIntervalUs     = 250;    // 4 kHz
constexpr uint32_t kWindowSamples        = 800;    // 200 ms = 10 mains cycles
constexpr uint32_t kMaxSampleGapUs       = 10000;  // > half a mains cycle → window discarded
constexpr uint32_t kMeasurementStaleMs   = RELAY_LIVE ? 1500 : 2000;  // no valid window this long while energized → trip (v1.8.0: 1.5 s in relay-live builds, sensor fault -> OFF <= 2 s)

// Real sensors (METER_ADC). ADC1 only (ADC2 is unusable with Wi-Fi). User-verified wiring.
constexpr int kCarCtPin = 34;               // SCT-013-100 "100A/1V" (voltage output, INTERNAL burden, user-confirmed),
                                            // on the EV charging line. The ONLY current sensor in the box.
constexpr int kVoltagePin = 35;             // ZMPT101B via 10k / 20k divider
constexpr int kHouseCtPin = 36;             // NOT INSTALLED (HOUSE_CT_INSTALLED=0): never read in the default build
// EV current sensor model — the ONE configuration value for the CT (Run 5).
// User-confirmed: SCT-013-100 labelled "100A/1V" = VOLTAGE-output variant with an
// INTERNAL burden resistor: 1 V RMS at 100 A, nominal scale 100 A per V RMS
// (before calibration). NO external burden resistor is assumed or required.
// The model can be changed at run time (app Settings / SET_CONFIG ct) to another
// voltage-output SCT-013 variant; the current-output SCT-013-000 (50 mA, needs an
// external burden) is NOT supported and is rejected.
constexpr const char* kEvCtDefaultModel = "SCT-013-100";
struct CtModelSpec { const char* model; float aPerVrms; };
constexpr CtModelSpec kCtModels[] = {
    {"SCT-013-100", 100.0f}, {"SCT-013-050", 50.0f}, {"SCT-013-030", 30.0f},
    {"SCT-013-020", 20.0f},  {"SCT-013-015", 15.0f}, {"SCT-013-010", 10.0f}, {"SCT-013-005", 5.0f},
};
// Nominal A per V RMS for a voltage-output model; 0 = unknown / unsupported (e.g. SCT-013-000).
inline float ctNominalAPerV(const char* model) {
  if (!model) return 0;
  for (const auto& m : kCtModels) {
    const char* a = m.model; const char* b = model;
    while (*a && *a == *b) { a++; b++; }
    if (!*a && !*b) return m.aPerVrms;
  }
  return 0;
}
constexpr float kCarCtNominalAPerV = 100.0f;   // = kCtModels[0] (default model)
// ADC signal at the charger settings (documentation / plausibility): 16-20 A on a
// 100 A/1 V CT = 0.16-0.20 V RMS = 0.45-0.57 V peak-to-peak around the ~1.65 V bias.
// Estimated noise floor ~0.2-0.3 A RMS (ESP32 ADC noise, eFuse-calibrated
// analogReadMilliVolts, 800 samples/window, per-window midpoint removal) - NOT
// measured on this board; kCtPersistA (0.3 A) and the thresholds below sit above it.
// Accuracy below ~1 A is limited.
constexpr float kHouseCtNominalAPerV = 100.0f;
constexpr float kAdcClipLowMv = 150, kAdcClipHighMv = 3100;  // 142 mV = ADC floor at 11 dB
constexpr float kAdcMidLowMv = 1400, kAdcMidHighMv = 1950;   // bias midpoint plausibility
constexpr float kAdcFlatP2pMv = 3;                            // stuck / no signal
// Current noise cut-off (DEFAULT; configurable at run time: NVS "sensorcal"/"icutA",
// serial `cal thr inoise <A>`). CT current counts only above this ...
// Source (2026-11-17 review, finding F4): the old 0.3 A was tuned with the
// SCT-013-050 at 50 A/V. At 100 A/V, 0.3 A = 3 mV RMS at the pin — no margin over
// the measured idle noise. Measured idle I_car pin noise (acRMS):
//   2.5-4.7 mV  firmware/test_results/sensor_vcal_noise_60s.log, sensor_after_gnd_fix.log (2026-10-19, good ground)
//   44-47 mV    sensor_after_bias_rewire.log (2026-10-20)
//   ~60-85 mV   fullcompletion_20261117/serial_readonly_baseline.log (mains off, ghost 7-8 A)
// 0.4 A = 4 mV RMS = 1.6x the median quiet-ground floor; single noisy windows
// are removed by the 3-window median + persistence. It stays below
// kNoLoadCurrentA (0.5 A). It CANNOT hide the 44-85 mV floors above: those are a
// grounding/wiring problem (finding F9) — measure with `cal noise`, fix the
// wiring, then set the cut-off from the measured floor (`cal noise` suggests 3x).
constexpr float kCtPersistA = 0.4f;
constexpr int kCtPersistWindows = 3;        // ... for this many consecutive windows (EMI bursts)
// No-AC voltage threshold (DEFAULT; NVS "sensorcal"/"noacV", serial `cal thr noac <V>`).
// Below it the voltage channel reports NO_AC (a valid "no supply" reading, 0 V)
// instead of pin noise × factor (finding F3: ~15 mV × 869 = ~13 V was shown).
// Source: with mains OFF the device showed 41-53 V (61 mV pin RMS × 869.1,
// fullcompletion_20261117/serial_passive_22s.log). 100 V is ~1.9x that, below
// the 150 V grid-present threshold and far below the 190 V protector trip, so
// it never changes a charging decision (grid presence still needs >= 150 V).
constexpr float kNoAcDefaultV = 100.0f;
constexpr float kNoAcMaxV = 149.0f;          // must stay below kGridPresentVrms
constexpr float kCurrentCutoffMaxA = 3.0f;   // a larger cut-off would hide real low charging currents
// Calibration guard: minimum AC RMS at the pin for a reference calibration.
constexpr float kCalMinSignalVMv = 100.0f;   // mains on the ZMPT gives ~260 mV (2026-10-19 logs)
constexpr float kCalMinSignalIMv = 20.0f;    // = 2 A at 100 A/V; use a known load (e.g. 2 kW heater ~ 9 A)
// Window plausibility (real sensors). Invalid windows are skipped; this many
// consecutive invalid windows raise SENSOR_FAULT (relay OFF), the same number of
// consecutive valid windows clear it.
constexpr float kFreqMinHz = 47.0f;
constexpr float kFreqMaxHz = 53.0f;
// v1.8.0: relay-live builds raise the fault after 5 windows (5 x <= 300 ms incl. quiet-bus gaps = 1.5 s,
// + loop <= 0.1 s -> coil OFF <= 2 s, host test test_sensor_fault_latency). Other builds keep 8 (~2 s).
constexpr int kSensorFaultWindows = RELAY_LIVE ? 5 : 8;
constexpr uint32_t kWindowPeriodMaxMs = 300;  // 200 ms sampling + quiet-bus wait (<= 100 ms, util/QuietBus.h)

// House load management (core/LoadManager.h; rules there). No house CT is
// installed (HOUSE_CT_INSTALLED=0): load management only runs on the simulated
// house reading (`house sim <A>`), otherwise it reports DISABLED.
constexpr float kDefaultHouseLimitA = 40.0f;  // until the real main breaker rating is known
constexpr float kMinHouseLimitA = 20.0f;      // must leave room for EV 16 A + 4 A margin
constexpr float kMaxHouseLimitA = 100.0f;     // SCT-013-100 range

// DEMO_MODE limits.
constexpr uint32_t kDemoMaxChargingMs = 60000;   // controller auto-stop
constexpr uint32_t kDemoRelayHardLimitMs = 65000;  // independent relay guard (loop)
// Displayed cost: EgyptERA residential Aug 2026 tier-1 rate (same default as the
// app's tariff). A session in the demo is far below the 50 kWh tier boundary.
constexpr float kDemoTariffEgpPerKwh = 0.68f;

// Supply voltage supervision.
// Overvoltage (unchanged): above 253 V (EN 50160 +10 %), debounced over
// kVoltageRangeWindows windows → blocking fault VOLTAGE_OUT_OF_RANGE.
constexpr float kVoltageMaxV = 253.0f;
constexpr int kVoltageRangeWindows = 5;     // consecutive windows (~1.2 s) to raise / clear
// Undervoltage (Run 6, user-confirmed; replaces the former 207 V lower limit):
// below 195 V RMS for 10 s CONTINUOUSLY → the session is PAUSED (relay OFF);
// resumes after >= 200 V for 30 s, only through the controller's normal
// automatic-resume path (core/AutoResume.h). Configurable (NVS "uvStopV",
// "uvStopS", "uvResV", "uvResS"; SET_CONFIG; serial `uv`), always > 190 V
// (VA-Protector UV trip). Rules: core/UndervoltagePolicy.h.
constexpr float kUvStopBelowV = 195.0f;
constexpr uint32_t kUvStopAfterMs = 10000;
constexpr float kUvResumeAtV = 200.0f;
constexpr uint32_t kUvResumeAfterMs = 30000;

// Supervision (software, NOT a certified protective function).
constexpr float    kOvercurrentMarginA   = 0.5f;
constexpr uint32_t kOvercurrentTripMs    = 2000;
constexpr float    kNoLoadCurrentA       = 0.5f;
constexpr uint32_t kNoLoadCompleteMs     = 20000;
constexpr uint32_t kCardStopHoldoffMs    = 3000;   // v1.8.0: a stop tap this soon after START is the same tap read twice
constexpr uint32_t kAuthTimeoutMs        = 90000;
constexpr uint32_t kContactorFeedbackMs  = 600;
// Welded contactor (core/WeldedDetector.h): current above kWeldedCurrentA (and
// >= 2x the current cut-off) for kWeldedRaiseMs while the contactor is
// commanded OPEN, judged kWeldedSettleMs after opening. Above every idle
// reading observed with the contactor open (max 3.68 A raw, 2026-11-17).
constexpr float    kWeldedCurrentA       = 4.0f;
constexpr uint32_t kWeldedRaiseMs        = 5000;
constexpr uint32_t kWeldedSettleMs       = 3000;

// Communication.
constexpr uint32_t kTelemetryPeriodMs    = 500;    // 2 Hz push
constexpr uint16_t kHttpPort             = 80;

// MFRC522 wiring (3.3 V module; ESP32 VSPI). IRQ is not connected (polled).
constexpr int kRfidSck = 18;
constexpr int kRfidMiso = 19;
constexpr int kRfidMosi = 23;
constexpr int kRfidSs = 5;     // SDA/SS
constexpr int kRfidRst = 22;
constexpr uint32_t kRfidPollMs = 80;          // card scan period (polls run only between measurement windows)
constexpr uint32_t kRfidFieldSettleMs = 5;     // antenna on -> first command (ISO 14443-3 >= 5 ms)
constexpr uint32_t kRfidQuietWaitMs = 300;     // max wait for a gap between measurement windows
constexpr uint32_t kRfidCardGoneMs = 1000;    // absent this long = removed (re-arms same card)
constexpr uint32_t kRfidHealthCheckMs = 2000; // VersionReg read-back period
constexpr uint32_t kRfidReinitMs = 3000;      // re-init attempt period while unhealthy
constexpr int kMaxCards = 10;                 // authorized card directory (NVS)

// Relay = contactor-coil driver. See hal/RelayController.h, core/CoilInterlock.h.
// GPIO12 is a strapping pin: LOW at reset is guaranteed by the external 10k pull-down.
constexpr int kRelayPin = 12;                 // HIGH = relay ON (via BC547) = coil energized
// Contactor anti-chatter (core/SwitchTiming.h, user requirement 30-60 s):
//   min OFF: no coil ON within this time after an OFF or a reset (START/RESUME
//            rejected MIN_SWITCH_INTERVAL; automatic resume waits);
//   min ON:  a load-management pause waits until the coil has been ON this long.
//   Protective / user OFFs (STOP, faults, grid loss, undervoltage, interlock) are NEVER delayed.
constexpr uint32_t kContactorMinOnMs = 30000;
constexpr uint32_t kContactorMinOffMs = 30000;
static_assert(kContactorMinOnMs >= 30000 && kContactorMinOnMs <= 60000, "min ON time must be 30-60 s");
static_assert(kContactorMinOffMs >= 30000 && kContactorMinOffMs <= 60000, "min OFF time must be 30-60 s");
// RelayLogic's own min OFF (independent second layer at the relay driver) = the same value.
constexpr uint32_t kRelayMinOffMs = kContactorMinOffMs;
// Coil interlock (core/CoilInterlock.h).
constexpr uint32_t kCoilHeartbeatMs = 1500;   // v1.8.0 (was 2000): loop() must refresh the relay within this (loop WDT is 5 s);
                                              // guard drop worst case = 1500 + 50 = 1550 ms < 2000 ms (test_coil_guard_timing)
constexpr uint32_t kCoilGuardPeriodMs = 50;   // v1.8.0 (was 100): independent esp_timer guard period
// MAINS_COMMISSIONED session length limits. Sized so a normal full charge is not
// cut: at 16 A x 230 V = 3.68 kW, 24 h = 88 kWh at the wall (a 0-100 % charge of
// an ~80 kWh battery incl. ~10 % losses). Slower settings take longer: at 10 A
// (2.3 kW) 24 h = 55 kWh; at the 6 A minimum 33 kWh.
//   kCommissionedMaxSessionMs — controller ends the session CLEANLY (AUTO_STOPPED).
//   kCommissionedMaxOnMs      — independent coil-interlock backstop, 2 min later
//                               (only reached if the controller failed to stop).
// Both restart after every OFF (pause / stop), like the coil ON time itself.
constexpr uint32_t kCommissionedMaxSessionMs = 24UL * 3600UL * 1000UL;
constexpr uint32_t kCommissionedMaxOnMs = kCommissionedMaxSessionMs + 120000UL;
static_assert(kCommissionedMaxOnMs > kCommissionedMaxSessionMs, "hard backstop must be after the clean stop");
constexpr uint32_t kEnrollWindowMs = 30000;   // `card add` waits this long for a card

// History.
constexpr int      kMaxSessions          = 12;
constexpr int      kMaxProfilePoints     = 180;
constexpr uint32_t kProfileStepS         = 10;
constexpr int      kMaxEvents            = 40;

}  // namespace cfg
