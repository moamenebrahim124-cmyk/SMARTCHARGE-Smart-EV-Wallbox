"""CT 50 Hz filter / adaptive gate results (6th flash) for v180_report_data.json."""
import json, os
p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "v180_report_data.json")
d = json.load(open(p, encoding="utf-8"))
d["changes"] = [r for r in d["changes"] if r[0] not in ("Below Noise Floor",)]
for r in d["changes"]:
    if r[0] == "Statistical CT noise gate with hysteresis":
        r[0] = "CT current: 50 Hz harmonic filter + adaptive gate"
        r[1] = ("Current = 50 Hz fundamental + 3rd/5th/7th harmonics (single-bin DFT over whole cycles, synced to the ZMPT "
                "frequency, 50 Hz fallback without mains); broadband RMS kept as raw diagnostic. Gate on the filtered value: "
                "floor F = max(mean + 4 sigma, max idle, 0.05 A) from the boot capture and automatic re-captures after 60 s idle "
                "with the coil OFF (then every 10 min); OFF = F, ON = F(1+0.2); both capped at 1.0 A; floor > 1.0 A -> "
                "'Calibration required'. Below the gate: 0.0 A / 0 W on TFT and app; the below-floor flag only in telemetry, "
                "serial and the engineering screen.")
        r[2] = ("Idle noise is broadband (0.5 % at 45-55 Hz); 4 bins keep ~1 % of white-noise power. Trade-off: even harmonics, "
                ">7th, inter-harmonics and DC are not counted - so faults, saturation and overcurrent stay on the raw path.")
d["changes"].append(["Faults on the raw path", "Overcurrent and welded-contactor detection use the raw broadband RMS; sensor validity and saturation use the raw pin statistics", "Never hidden by the filter or the gate"])
d["changes"].append(["Guard timing", "Coil heartbeat 2000 -> 1500 ms, guard period 100 -> 50 ms: worst-case drop 1550 ms (host test test_coil_guard_timing); drop time now measured inside the guard; loopMaxOnMs in [stat]", "Step 11 measured 2039 ms (> 2000 ms)"])
d["software_tests"][0] = ["Firmware host suites (g++): 19 suites incl. test_harmonic_rms (21), test_noise_gate (784), test_coil_guard_timing (1262), test_build_profiles (37)", "ALL PASSED"]
d["software_tests"].insert(1, ["test_harmonic_rms", "6 A + h3/h5/h7 at 49.7/50/50.3 Hz: 0.00 %; with 1.48 A noise <= 1.67 %; 32 A + noise < 2 %; white noise 1.48 A -> 0.25 A worst, 3 A -> 0.51 A. Real 2026-11-28 USB windows (92 mV broadband): only 0.65-2.48 A (>= 3.3x reduction, < 1 A NOT reached on that old capture)"])
d["software_tests"].insert(2, ["test_coil_guard_timing", "guard drop <= 1550 ms for every timer phase; guard latch holds; after any reset no ON without a new card grant (remembered authId rejected)"])
for r in d["software_tests"]:
    if r[0].startswith("Flutter"):
        r[1] = "373 pass, 3 skipped (pre-existing), analyzer clean; codec tests for the no-load flag, 0.0 A below the gate and 'Calibration required'. No APK built."
    if r[0].startswith("Firmware compile"):
        r[1] = "OK, 1 409 111 bytes (71 %)"
d["flash"].append(["6th (22:23) = current", "sha256 6d84e9c1780b4410bd9baa93b01be80cbb4f66a046c44a35a77b67c28bee169c - 50 Hz filter, adaptive gate, raw-path faults, guard 1500+50 ms"])
d["ct_v180"] = [
    ["Idle 22:25-22:28, mains OFF (50 Hz fallback), USB, box open", "broadband mean 3.22 mV = 0.322 A, max 11.18 mV = 1.118 A | filtered mean 0.58 mV = 0.058 A, max 2.23 mV = 0.224 A | shown 0.00 A (18/18)"],
    ["Idle 22:29-22:33, mains ON 218-219 V, synced 49.97-50.11 Hz, USB, box open", "broadband mean 3.34 mV = 0.334 A, max 16.31 mV = 1.631 A | filtered mean 0.50 mV = 0.050 A, max 2.26 mV = 0.226 A | shown 0.00 A (19/19)"],
    ["Adaptive floor on the board", "boot capture #1 gate OFF 0.51 / ON 0.61 A; automatic idle re-capture #2 after 60 s: mean 0.067, sigma 0.086, max 0.347 A -> gate OFF 0.41 / ON 0.50 A; no calibration flag"],
    ["Pending (owner)", "same capture with the enclosure closed; comparisons GPIO34 tied to the bias midpoint and VIN without USB were not run"],
]
d["noload"][10]["result"] += ". Analysis: click 1 = pull-in 21:35:37.192, click 2 = guard release 21:35:44.599; after the WDT reset GPIO12 read 0 on every line; no re-energize path in code (host test). Repeat with mains ON: pending"
d["pending"] = [p for p in d["pending"] if not p.startswith("CT raw captures")]
d["pending"].insert(0, "Step 11 repeat with mains ON (guard <= 1550 ms on the board) and step 12 panic test.")
d["pending"].insert(1, "CT idle capture with the enclosure closed (owner).")
json.dump(d, open(p, "w", encoding="utf-8"), indent=2, ensure_ascii=False)
print("filled")
