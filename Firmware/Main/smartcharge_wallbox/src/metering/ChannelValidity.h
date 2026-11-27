#pragma once
// Per-channel measurement validity (full-completion run, 2026-11-17).
//
// Pure C++ (no Arduino): host-tested in firmware/test/test_channel_validity.
//
// Before this change ONE window flag (`windowValid`) blanked BOTH channels when
// either sensor misbehaved (finding F1), a flat voltage signal was always
// treated as "0 V, no grid" even at a rail (F5), ~15 mV of pin noise on the
// voltage channel was shown as ~13 V (F3), and the per-sensor fault flags could
// never be raised with real sensors (F6).
//
// Now every channel gets its own state:
//   valid   : OK, NO_AC (voltage below the configurable no-AC threshold — a
//             measurement of "no supply", not a fault), NO_LOAD (current below
//             the configurable noise cut-off — 0 A)
//   invalid : STARTING, NOT_CALIBRATED, FLAT_SIGNAL, FLAT_AT_RAIL (sensor
//             disconnected / shorted), MIDPOINT_OUT_OF_RANGE, CLIPPING,
//             FREQ_OUT_OF_RANGE (voltage only)
// An invalid channel carries no value (null on the wire). A fault in one
// channel never hides the other. Power, PF and energy need BOTH channels valid.
// Sustained invalid data on a channel raises that channel's fault (debounced);
// SENSOR_FAULT stays the aggregate blocking fault (protection unchanged).

#include <cmath>
#include <cstdint>

namespace chv {

// Raw ADC window classification (same order as AdcChannel::Status).
// Error = generic failure reported by a sensor without ADC detail (simulated sensors).
enum class Raw : uint8_t { Starting, Ok, NotCalibrated, Flat, MidpointOut, Clipping, Error };

enum class State : uint8_t {
  Ok,
  NoAc,
  NoLoad,
  Starting,
  NotCalibrated,
  FlatSignal,
  FlatAtRail,
  MidpointOut,
  Clipping,
  FreqOut,
  Error,
  NotInstalled,  // no sensor fitted on this channel (build config): no value, no fault
  BelowNoiseFloor,  // current below the measured CT noise floor (CT_NOISE_FILTER): used as 0 A, never shown as measured
};

inline bool valid(State s) {
  return s == State::Ok || s == State::NoAc || s == State::NoLoad || s == State::BelowNoiseFloor;
}

inline const char* wire(State s) {
  switch (s) {
    case State::Ok: return "OK";
    case State::NoAc: return "NO_AC";
    case State::NoLoad: return "NO_LOAD";
    case State::Starting: return "STARTING";
    case State::NotCalibrated: return "NOT_CALIBRATED";
    case State::FlatSignal: return "FLAT_SIGNAL";
    case State::FlatAtRail: return "FLAT_AT_RAIL";
    case State::MidpointOut: return "MIDPOINT_OUT_OF_RANGE";
    case State::Clipping: return "CLIPPING";
    case State::FreqOut: return "FREQ_OUT_OF_RANGE";
    case State::Error: return "SENSOR_ERROR";
    case State::NotInstalled: return "NOT_INSTALLED";
    case State::BelowNoiseFloor: return "BELOW_NOISE_FLOOR";
  }
  return "UNKNOWN";
}

// Plausibility limits on the pin (mV) and the grid (V / Hz).
struct Limits {
  float clipLowMv = 150, clipHighMv = 3100;  // cfg::kAdcClipLowMv / kAdcClipHighMv
  float midLowMv = 1400, midHighMv = 1950;   // cfg::kAdcMidLowMv / kAdcMidHighMv
  float railMarginMv = 50;                   // "at a rail" = within this of a clip limit or beyond
  float gridPresentV = 150;                  // cfg::kGridPresentVrms
  float fMinHz = 47, fMaxHz = 53;            // cfg::kFreqMinHz / kFreqMaxHz
};

// A flat signal (no AC content) is "at a rail" when its mean sits at/near the
// ADC floor or ceiling: the sensor output is disconnected, shorted or unpowered.
inline bool atRail(float meanMv, const Limits& l) {
  return !(meanMv > l.clipLowMv + l.railMarginMv && meanMv < l.clipHighMv - l.railMarginMv);
}

// Voltage channel. `vrms` = RMS in volts after offset removal (factor applied);
// `freqHz` = estimated mains frequency (NAN if unknown).
// ── Mains presence (fw 1.7.1, 2026-11-28) ─────────────────────────────────
// Bench finding: with NO mains connected, ripple/ground-loop noise on the ZMPT
// supply gave 97-147 mV RMS at GPIO35 = 82-123 V after the 840 V/V calibration
// factor, with NO valid 50 Hz zero crossings. The old rule (only "< 100 V =
// NO_AC") showed those windows as a measured ~120 V. A window now counts as
// mains only if ALL hold:
//   - RMS >= gridPresentV (150 V). Real mains behind the VA-Protector is never
//     below its 190 V trip, so 80-150 V cannot be real supply at the ZMPT;
//   - at least kMinCrossings rising 50 Hz zero crossings (a 200 ms window holds 10);
//   - frequency within fMinHz..fMaxHz (47-53 Hz);
//   - crest factor (peak / RMS) of a sine: kCrestMin..kCrestMax (sine = 1.414;
//     broadband noise ~3-4; clipped/square-ish ripple < 1.2).
// Anything else is "No AC": reported as 0 V, grid absent, never a scaled noise value.
enum class MainsReason : uint8_t { Ok, BelowThreshold, No50Hz, NotSine };

inline const char* wire(MainsReason r) {
  switch (r) {
    case MainsReason::Ok: return "OK";
    case MainsReason::BelowThreshold: return "BELOW_THRESHOLD";
    case MainsReason::No50Hz: return "NO_50HZ";
    case MainsReason::NotSine: return "NOT_SINE";
  }
  return "BELOW_THRESHOLD";
}

constexpr int kMinCrossings = 7;
constexpr float kCrestMin = 1.2f, kCrestMax = 1.8f;

/// Is this window real mains? vrms in volts (offset removed per window), vpeak =
/// largest |v - mean| in volts, crossings = rising zero crossings in the window.
/// rawCrossings = every rising crossing (hysteresis only): a 50 Hz waveform has as many
/// as accepted periods; 100 Hz ripple has twice as many (it would otherwise look like 50 Hz).
inline MainsReason mainsCheck(float vrms, float vpeak, float freqHz, int crossings, const Limits& l,
                              int rawCrossings = -1) {
  if (!(vrms >= l.gridPresentV)) return MainsReason::BelowThreshold;
  if (crossings < kMinCrossings || !(freqHz >= l.fMinHz && freqHz <= l.fMaxHz)) return MainsReason::No50Hz;
  if (rawCrossings >= 0 && rawCrossings > crossings + 1) return MainsReason::No50Hz;
  const float crest = vpeak / vrms;
  if (!(crest >= kCrestMin && crest <= kCrestMax)) return MainsReason::NotSine;
  return MainsReason::Ok;
}

/// Voltage channel with the mains-presence rule (fw 1.7.1). Same result as
/// classifyVoltage() for every raw status except Raw::Ok, where a window that
/// is not mains (see mainsCheck) is NoAc - never a scaled noise value.
inline State classifyVoltageMains(Raw raw, float meanMv, float vrms, float vpeak, float freqHz, int crossings,
                                  float noAcBelowV, const Limits& l, MainsReason* why = nullptr,
                                  int rawCrossings = -1) {
  if (why) *why = MainsReason::BelowThreshold;
  if (raw != Raw::Ok) {
    switch (raw) {
      case Raw::Starting: return State::Starting;
      case Raw::NotCalibrated: return State::NotCalibrated;
      case Raw::Clipping: return State::Clipping;
      case Raw::MidpointOut: return State::MidpointOut;
      case Raw::Error: return State::Error;
      case Raw::Flat:
        if (atRail(meanMv, l)) return State::FlatAtRail;
        if (meanMv < l.midLowMv || meanMv > l.midHighMv) return State::MidpointOut;
        return State::NoAc;
      case Raw::Ok: break;
    }
  }
  if (!(vrms >= 0)) return State::Starting;
  if (vrms < noAcBelowV) return State::NoAc;
  const MainsReason r = mainsCheck(vrms, vpeak, freqHz, crossings, l, rawCrossings);
  if (why) *why = r;
  if (r == MainsReason::Ok) return State::Ok;
  // A clean, sine-shaped >= 150 V signal with >= 7 crossings at the wrong
  // frequency is real but abnormal supply: keep the old FREQ_OUT_OF_RANGE path.
  if (r == MainsReason::No50Hz && crossings >= kMinCrossings && freqHz > 0 &&
      (rawCrossings < 0 || rawCrossings <= crossings + 1)) {
    const float crest = vpeak / vrms;
    if (crest >= kCrestMin && crest <= kCrestMax) return State::FreqOut;
  }
  return State::NoAc;
}

/// Active power of a window (W). Only real mains (voltage state OK) with a valid,
/// non-zero current carries power; NO_AC / no load = 0 W, so energy and cost never
/// accumulate without mains. Invalid channels give NAN (no value).
inline float windowPowerW(State v, State i, float currentA, float activeW) {
  if (!valid(v) || !valid(i)) return NAN;
  if (v != State::Ok || !(currentA > 0.0f)) return 0.0f;
  return activeW > 0.0f ? activeW : 0.0f;
}

inline State classifyVoltage(Raw raw, float meanMv, float vrms, float freqHz, float noAcBelowV, const Limits& l) {
  switch (raw) {
    case Raw::Starting: return State::Starting;
    case Raw::NotCalibrated: return State::NotCalibrated;
    case Raw::Clipping: return State::Clipping;
    case Raw::MidpointOut: return State::MidpointOut;
    case Raw::Error: return State::Error;
    case Raw::Flat:
      // F5: flat at the bias midpoint = the ZMPT sees no mains (valid "no AC");
      // flat at a rail = sensor fault (disconnected / shorted / unpowered).
      if (atRail(meanMv, l)) return State::FlatAtRail;
      if (meanMv < l.midLowMv || meanMv > l.midHighMv) return State::MidpointOut;
      return State::NoAc;
    case Raw::Ok: break;
  }
  if (!(vrms >= 0)) return State::Starting;  // NAN: no window yet
  // F3: below the no-AC threshold the reading is pin noise × factor, not a voltage.
  if (vrms < noAcBelowV) return State::NoAc;
  if (vrms >= l.gridPresentV && !(freqHz >= l.fMinHz && freqHz <= l.fMaxHz)) return State::FreqOut;
  return State::Ok;
}

// Current channel before the noise cut-off. A flat current signal stays invalid
// (unchanged from the previous firmware: a CT channel normally shows noise).
inline State classifyCurrentRaw(Raw raw, float meanMv, const Limits& l) {
  switch (raw) {
    case Raw::Starting: return State::Starting;
    case Raw::NotCalibrated: return State::NotCalibrated;
    case Raw::Clipping: return State::Clipping;
    case Raw::MidpointOut: return State::MidpointOut;
    case Raw::Error: return State::Error;
    case Raw::Flat: return atRail(meanMv, l) ? State::FlatAtRail : State::FlatSignal;
    case Raw::Ok: break;
  }
  return State::Ok;
}

// After the persistence / noise cut-off filter: 0 A from a valid channel = NO_LOAD.
inline State finishCurrent(State s, float filteredA) {
  if (s == State::Ok && !(filteredA > 0.0f)) return State::NoLoad;
  return s;
}

// Per-channel debounce: n consecutive invalid windows raise the fault, n
// consecutive valid windows clear it.
struct Debounce {
  int bad = 0, good = 0;
  bool fault = false;
  void update(bool isValid, int n) {
    if (isValid) {
      bad = 0;
      if (good < n) good++;
      if (fault && good >= n) fault = false;
    } else {
      good = 0;
      if (bad < n) bad++;
      if (bad >= n) fault = true;
    }
  }
};

// What the window may publish, given both channel states.
struct Derived {
  bool powerValid;  // power / PF / energy may be computed
  bool anyInvalid;
};
inline Derived derive(State v, State i) { return {valid(v) && valid(i), !valid(v) || !valid(i)}; }

// Suggested thresholds from a measured idle noise floor (pin AC RMS, mV).
// k = safety margin (documented default 3×). Returned in engineering units.
inline float suggestThreshold(float noiseMvRms, float factorPerV, float k = 3.0f) {
  if (!(noiseMvRms >= 0) || !(factorPerV > 0)) return NAN;
  return noiseMvRms / 1000.0f * factorPerV * k;
}

// Calibration guard: refuse a new factor unless the channel is in a clean state.
enum class CalRefusal : uint8_t { None, Clipping, MidpointOut, FlatOrNoSignal, Starting, TooSmall };
inline const char* wire(CalRefusal r) {
  switch (r) {
    case CalRefusal::None: return "OK";
    case CalRefusal::Clipping: return "CLIPPING";
    case CalRefusal::MidpointOut: return "MIDPOINT_OUT_OF_RANGE";
    case CalRefusal::FlatOrNoSignal: return "NO_SIGNAL";
    case CalRefusal::Starting: return "NO_WINDOW_YET";
    case CalRefusal::TooSmall: return "SIGNAL_TOO_SMALL";
  }
  return "UNKNOWN";
}
// `pinAcRmsMv` = AC RMS at the pin; a reference calibration needs a signal
// well above noise (>= minSignalMv) and min/max/mean inside the limits.
inline CalRefusal calibrationGuard(float minMv, float maxMv, float meanMv, float pinAcRmsMv, float minSignalMv,
                                   const Limits& l) {
  if (!(meanMv >= 0)) return CalRefusal::Starting;
  if (minMv <= l.clipLowMv || maxMv >= l.clipHighMv) return CalRefusal::Clipping;
  if (meanMv < l.midLowMv || meanMv > l.midHighMv) return CalRefusal::MidpointOut;
  if (!(pinAcRmsMv > 0)) return CalRefusal::FlatOrNoSignal;
  if (pinAcRmsMv < minSignalMv) return CalRefusal::TooSmall;
  return CalRefusal::None;
}

}  // namespace chv
