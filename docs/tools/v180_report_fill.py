"""Fills the software / earlier-measured parts of v180_report_data.json (run once)."""
import json
import os

p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "v180_report_data.json")
d = json.load(open(p, encoding="utf-8"))
d["changes"] = [
    ["Version and name: SMARTCHARGE v1.8.0", "FW_VERSION 1.8.0, FW_PRODUCT 'SMARTCHARGE v1.8.0' on the boot banner, TFT header and telemetry (device.product)", "Separate, identifiable build; the 1.7.1 release is kept as baseline"],
    ["No-load contactor test profile", "Relay-live profile DEMO_MODE=1 + RELAY_HW_DISABLED=0 with the existing compile-time interlocks (real sensors, real MFRC522, no simulation hooks). User-visible text says NO-LOAD TEST, never DEMO or charging", "Contactor coil switching only; outputs 2/4 empty"],
    ["No charging claim", "TFT: 'Contactor test ready', 'CONTACTOR ON/OFF', footer 'NO-LOAD TEST - NOT A CHARGER', no kWh / EGP; app: NO-LOAD CONTACTOR TEST banner when device.demo is true", "Owner rule: never claim charging capability"],
    ["Relay OFF at boot", "Unchanged: relay.begin() is the first statement of setup(), GPIO12 latched LOW before pinMode OUTPUT; the boot banner now prints the reset reason and when GPIO12 was driven LOW", "Evidence for the boot / reset / watchdog / failure tests"],
    ["Sensor fault -> relay OFF <= 2 s", "Relay-live builds: SENSOR_FAULT after 5 invalid windows (was 8); measurement-stale trip at 1.5 s (was 2 s). Budget 5 x 300 ms + 100 ms = 1.6 s (host test)", "8 windows could reach ~2 s plus loop latency, i.e. over the 2 s requirement"],
    ["OFF-only self-tests (serial only)", "selftest sensorfault (forces the CT channel FLAT through the real validity -> debounce -> fault path and prints the measured latency); selftest hang (loop stops, the esp_timer guard must drop GPIO12, then WDT reset); selftest panic (abort -> reset)", "Lets the owner time the fault trip and the watchdog path with the enclosure closed; none of them can turn the coil ON"],
    ["guardTrips reported", "hw.guardTrips in telemetry (also in the 10 s [stat] serial line)", "Required result: guardTrips = 0 in normal operation"],
    ["Statistical CT noise gate with hysteresis", "Boot capture of 20 idle windows: mean, sample sigma and max of the raw window RMS. Floor F = max(cut-off, mean + k sigma, max idle), k = 4; closes below F, opens above F(1+h), h = 0.20; both configurable (serial cal gate <k> <hyst>, NVS). Raw window RMS kept (sensors.detail.current.rawA)", "Replaces the fixed 1.5 x factor; the hysteresis band lies above the noise, so noise cannot hold the gate open"],
    ["Below Noise Floor", "CT_NOISE_FILTER=1 in the no-load build: values under the gate are BELOW_NOISE_FLOOR (0 A / 0 W internally, telemetry currentA null, TFT 'I<floor' / 'Current: Below Noise Floor')", "Never a bare 0.00 A and no energy from noise; validity faults, saturation (clipping) and overcurrent are decided outside the gate"],
    ["MCB naming", "Code comment and integration report now name the bticino FA811C25 C25 (was Schneider)", "Owner's hardware list"],
    ["Mains presence (1.7.1)", "Unchanged; host suite test_mains_presence passes", "Keep the 'No AC' logic intact"],
]
d["baseline"] = ("Baseline: firmware 1.7.1 (relay-OFF build) is preserved as git tag fw-v1.7.1 (commit a8558ed) and as binaries in "
                 "firmware/releases/v1.7.1 with SHA256SUMS; the app image hash 3049f1aa... matches the 1.7.1 flash record. Restore: "
                 "esptool write-flash 0x10000 smartcharge_wallbox.ino.bin (keeps NVS). v1.8.0 is built into its own folder.")
d["board"] = [
    ["Chip", "ESP32-D0WD-V3 revision v3.1, dual core 240 MHz, 40 MHz crystal", "esptool chip-id, COM7"],
    ["Flash", "4 MB, manufacturer 0x5e, device 0x4016; flash voltage set by strapping pin: 3.3 V", "esptool flash-id"],
    ["GPIO12 strapping eFuses", "XPD_SDIO_FORCE = 0, XPD_SDIO_REG = 0: GPIO12 is sampled at reset; HIGH would select 1.8 V flash and the chip would not boot", "espefuse summary"],
    ["Consequence", "GPIO12 must be LOW at every reset; held by the 10 k base pull-down and the chip's reset state (input). The firmware drives it LOW first in setup().", "code + eFuse"],
    ["Optional fix (not done)", "espefuse set-flash-voltage 3.3V makes the strap irrelevant; irreversible, owner's decision", "-"],
]
d["ct_summary"] = ("Measured earlier on 2026-11-28 (fw 1.7.3 relay-OFF, raw ADC windows over serial / Wi-Fi, host recompute with numpy). "
                   "In every case the firmware Irms equals the independent host recomputation within 1.5 %, and amps = pin mV RMS x 0.1, "
                   "so the '9 A' is real noise at GPIO34, not a scaling bug. The noise is broadband (0.5 % of the power in 45-55 Hz); "
                   "a real 9 A load would put ~100 % at 50 Hz.")
d["ct_cases"] = [
    ["Baseline: USB connected, sensor GND via the relay 5 V supply", "90.8 mV", "9.08 A"],
    ["Laptop on battery (USB still connected)", "88.3 mV", "8.84 A"],
    ["SCT jack unplugged (pin floats, bias lost)", "186 mV, 50 Hz hum", "invalid MIDPOINT_OUT (correctly not a value)"],
    ["ESP32 on VIN, USB removed, read over Wi-Fi", "30.2 mV", "3.02 A"],
    ["Sensor GND wired directly to an ESP32 GND pin", "15.4 mV", "1.54 A"],
    ["Star: sensor + relay GND on the same ESP32 GND pin", "13.9 mV", "1.39 A"],
    ["+ RC 1 k / 100 nF at GPIO34, bias decoupled", "14.8 mV", "1.48 A (no change)"],
    ["Same, TFT disabled (build flag)", "9.9 mV", "0.99 A"],
    ["Same, TFT and RFID disabled", "2.44 mV", "0.24 A (meets the 4 mV target)"],
]
d["calibration"] = [
    ["Sensor ratio", "SCT-013-100 labelled '100A/1V' (owner): voltage-output variant with internal burden, nominal 100 A per V. Not treated as proven: no reference load has been measured."],
    ["Burden resistor", "Internal to the sensor (no external burden in the owner's wiring). Physical confirmation (DC resistance tip-sleeve of the unplugged jack) is PENDING."],
    ["ADC configuration", "ADC1, 12 bit, 11 dB attenuation on GPIO34, analogReadMilliVolts with eFuse Vref calibration."],
    ["Voltage conversion", "read(): mV / 1000 x factor - mV to V once, x A/V once; the bias is removed per window by PowerCalculator (mean subtraction)."],
    ["Calibration constant", "NVS sensorcal/i1 absent -> nominal 100 A/V (device reports NOMINAL)."],
    ["Scaling applied once", "Host test test_ct_scaling (14/14): 90 mV -> 9.00 A, 1 V -> 100 A, DC -> 0 A; 5 real windows replayed equal the firmware Irms."],
]
d["calibration_status"] = ("UNVERIFIED. The scaling path is proven correct in software; the absolute factor (100 A/V) is nominal and needs a "
                           "reference load and a clamp meter (cal i1 ref), which a no-load setup cannot provide. Current readings stay labelled uncalibrated.")
d["gate_method"] = ("From the boot capture (20 idle windows; the coil is OFF for at least 30 s after any reset) the firmware stores the mean (mu), "
                    "the sample standard deviation (sigma, n-1) and the maximum of the per-window raw RMS. Floor F = max(cut-off, mu + k sigma, max idle), "
                    "k = 4: for roughly normal window-to-window scatter an idle window exceeds mu + 4 sigma with probability ~3e-5; the max-idle term covers "
                    "non-normal tails seen during the capture. The gate closes below F and opens only above F(1 + h), h = 0.20, so the hysteresis band "
                    "lies above the noise. Host test with the measured production-build noise (1.48 A RMS): the gate never opened in 2000 synthetic "
                    "windows and 0 Wh accumulated; a real 6 A passed within 2 %, 32 A within 1 %. This does not fix the noise: a real current below F "
                    "(about 1.6 A at today's noise) is not seen.")
d["backend"] = ("start_demo.bat starts cloud/scripts/demo_server.mjs on the laptop (port 8787), prints the laptop's LAN IP and the address for "
                "the app, and reports 'AI: OFFLINE' when there is no GEMINI_API_KEY or no internet (the app then uses its Offline AI). The smoke "
                "start on 2026-11-28 printed the Wi-Fi IP and 'AI: OFFLINE - no GEMINI_API_KEY'. No APK was built.")
d["limitations"] = [
    "Not an EV charger: no control pilot (IEC 61851), no outlet, outputs 2/4 disconnected.",
    "The RCCB is Type AC (no smooth-DC fault detection); an EV installation needs Type A plus RDC-DD, or Type B.",
    "No coil snubber, no 2 A coil fuse and no emergency stop are fitted.",
    "No contactor auxiliary contact: the contactor state is inferred from the coil output, not measured.",
    "CT current is uncalibrated (nominal 100 A/V); idle noise with TFT and RFID active is ~14.8 mV (~1.5 A), above the 4 mV target.",
    "Software overcurrent and fault handling are supervision, not certified protection; the MCB and RCCB remain the protection.",
    "The no-load build auto-stops after 60 s (hard coil limit 65 s); START is refused for 30 s after any reset (minimum OFF time).",
]
json.dump(d, open(p, "w", encoding="utf-8"), indent=2, ensure_ascii=False)
print("filled")
