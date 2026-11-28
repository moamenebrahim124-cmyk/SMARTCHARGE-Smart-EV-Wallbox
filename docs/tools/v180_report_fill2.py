"""Final results for v180_report_data.json (from firmware/test_results/flash_1.8.0_20261128/RESULTS.md)."""
import json
import os

p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "v180_report_data.json")
d = json.load(open(p, encoding="utf-8"))

# The TFT disclaimer was removed at the owner's request; extra fixes found on hardware.
for row in d["changes"]:
    if row[0] == "No charging claim":
        row[1] = ("TFT keeps the normal product screen (owner's request: no 'no load' / 'not a charger' text): 'Ready', "
                  "'CONTACTOR ON/OFF', 'Tap the same card to stop', no kWh / EGP. App: NO-LOAD CONTACTOR TEST banner when "
                  "device.demo is true. Serial event texts in this build say 'Contactor coil OFF' instead of charging wording.")
d["changes"] += [
    ["RFID self-check bug (found on hardware)", "Since 1.7.4 the antenna is switched off before the self-check, which required it on, so every init failed (VersionReg 0x18 clone). The antenna-driver check now runs in initChip() before AntennaOff; health checks verify only the SPI register read-back. `rfid diag` (read-only) moved above the simulation-command gate.", "1st flash: reader reported as not detected although SPI worked"],
    ["Card tap starts (found on hardware)", "No-load build: an accepted card calls startCharging() (preconditions, 30 s minimum OFF time, single-use grant, coil interlock); the granted card tapped again in READY retries START", "Firmware only authorized on a tap; START came from the app - not the owner's spec 'tap -> relay ON'"],
    ["No-current session end disabled (found on hardware)", "No-load build only: the 'I < 0.5 A for 20 s -> session complete' rule is skipped (outputs empty, so it always fired); the card stop, 60 s auto-stop and 65 s coil limit remain", "Contactor released by itself 20 s after start"],
    ["Card-stop hold-off 3 s (found on hardware)", "A stop tap within 3 s of START is ignored (kCardStopHoldoffMs)", "One physical tap was read twice: coil ON and OFF in the same millisecond (owner heard a very short click)"],
]
d["software_tests"] = [
    ["Firmware host suites (g++, no ESP32): 17 suites incl. new test_noise_gate (35 checks) and test_build_profiles (32 checks)", "ALL PASSED (final run after the last firmware change)"],
    ["test_noise_gate", "idle 1.48 A noise: 0 of 2000 windows open the gate, 0 Wh; hysteresis open/close; noise closes the gate after a real current; 6 A within 2 %, 32 A within 1 %; fault budget 5 x 300 + 100 = 1600 ms; stale trip 1500 ms"],
    ["test_ct_scaling", "14/14 - 100 A/V applied exactly once, real windows replayed"],
    ["test_mains_presence", "105/105 - 1.7.1 'No AC' logic unchanged"],
    ["Firmware compile (arduino-cli, esp32 core 3.3.12, min_spiffs, -DDEMO_MODE=1 -DRELAY_HW_DISABLED=0)", "OK, 1 399 779 bytes (71 %)"],
    ["Backend (node --test, cloud/)", "113/113 pass"],
    ["Flutter (flutter test) + analyze of the changed files", "372 pass, 3 skipped (pre-existing), 0 analyzer issues; new codec test for the no-load flag. Run before the final firmware fixes (Dart code unchanged since). No APK built."],
]
d["flash"] = [
    ["Tool", "esptool 5.3.1 write-flash 0x10000 (app partition only; NVS with cards / calibration kept), COM7, 921600 baud"],
    ["1st (20:49)", "sha256 7c0d1499...5420 - RFID self-check bug"],
    ["2nd (20:55)", "sha256 6b4a2d63...dd7d - RFID fix, normal TFT text"],
    ["3rd (21:11)", "sha256 30c10d93...20e8 - card tap starts"],
    ["4th (21:18)", "sha256 f052e4ab...ff66 - no-current stop disabled"],
    ["5th (21:32) = final", "sha256 0a8fe474d99555a0149f20f6601d6b09226d32224b2a96fff6018713cf86a8cd - 3 s card-stop hold-off; 'Hash of data verified'"],
    ["Printed before every flash", "version + build type, board, COM port, relay switching ENABLED, no EV charging claim"],
]
d["noload"] = [
    {"n": "1", "step": "Continuity, mains OFF", "expected": "A2-3 / COM-1 continuity, A1-A2 coil, 1-3 open", "result": "0 ohm / 0 ohm / ~1.92 kohm / open - PASS", "source": "owner"},
    {"n": "2", "step": "Boot, mains OFF", "expected": "GPIO12 LOW first; TFT header, No AC; relay LED off", "result": "GPIO12 LOW at 80 ms; header + 'No AC' shown; relay LED off - PASS", "source": "serial + owner"},
    {"n": "3", "step": "Mains ON", "expected": "no click, LED off, scan screen", "result": "no click, LED off, 'scan RFID'; 226.4-226.8 V, 49.98-50.04 Hz - PASS", "source": "owner + serial"},
    {"n": "4", "step": "EN reset x2 with mains ON", "expected": "no click", "result": "no click, LED off; GPIO12 LOW at 80/81 ms - PASS", "source": "owner + serial"},
    {"n": "5", "step": "5 V at relay module, relay OFF", "expected": ">= 4.75 V", "result": "4.9 V - PASS", "source": "owner"},
    {"n": "6", "step": "Card tap -> contactor ON", "expected": "one click, LED on, CONTACTOR ON", "result": "1st try: no START (firmware design, fixed). Retry: click, LED on, CONTACTOR ON; COIL ON 1.2 s after the tap - PASS", "source": "owner + serial"},
    {"n": "7", "step": "5 V with relay ON", "expected": ">= 4.75 V", "result": "4.8 V during the ON period - PASS (the 1st-try 4.8 V was with the relay OFF and is not counted)", "source": "owner + serial"},
    {"n": "8", "step": "Tap same card -> OFF", "expected": "release click, LED off", "result": "stayed ON 14.8 s, released on the 2nd tap, LED off - PASS", "source": "owner + serial"},
    {"n": "9", "step": "Sensor fault -> coil OFF <= 2 s", "expected": "<= 2000 ms", "result": "250 ms (selftest sensorfault, invalid-while-energized rule) - PASS; owner observation not reported", "source": "serial"},
    {"n": "10", "step": "guardTrips in normal operation", "expected": "0", "result": "0 in every status line before step 11 - PASS", "source": "serial"},
    {"n": "11", "step": "Loop hang (watchdog)", "expected": "guard drop ~2 s, WDT reset, no click on reboot", "result": "two clicks; guard drop after 2039 ms; task-WDT reset, GPIO12 LOW at 80 ms. Open: owner saw the green relay-status LED 'steady'; with mains OFF it was off and the firmware held GPIO12 LOW; mains-ON idle check skipped", "source": "owner + serial"},
    {"n": "12", "step": "Firmware failure (abort)", "expected": "reset, coil drops", "result": None, "source": "not run (skipped)"},
]
d["ct_v180"] = [
    ["Boot capture 21:11 (USB connected, mains off)", "noise floor 0.55 A, gate floor 2.11 A"],
    ["Boot capture 21:18 (USB connected, mains on)", "noise floor 0.98 A, gate floor 3.40 A"],
    ["Boot capture 21:32 (USB connected, mains on)", "noise floor 0.53 A, gate floor 2.03 A"],
    ["Displayed current at idle (all captures)", "BELOW NOISE FLOOR - never a bare 0.00 A; 0 W, 0 Wh"],
    ["Not done in this work", "the four requested comparison captures with v1.8.0 (SCT plugged, GPIO34 tied to the bias midpoint, laptop on battery, VIN without USB): owner physical steps, skipped. The fw 1.7.3 captures of the same day cover SCT plugged / jack out / battery / VIN; the bias-midpoint tie was never done."],
]
d["ct_root_cause"] = ("Supported by the 2026-11-28 measurements: the ~9 A was real broadband pin noise, not a scaling bug (firmware = host "
                      "recompute within 1.5 %). Measured contributors: the USB connection (90.8 -> 30.2 mV), the sensor ground returning "
                      "through the relay 5 V supply (-> 13.9 mV with a star ground), TFT bus activity (~5 mV) and MFRC522 SPI polling "
                      "(~7.5 mV); without TFT and RFID the floor is 2.44 mV. The effect of the 1.7.4/1.8.0 quiet bus on that floor has "
                      "not been measured with a raw capture over Wi-Fi on VIN, so no claim is made about it.")
d["pending"] = [
    "Mains-ON idle check of the green relay-status LED after the watchdog test (owner skipped).",
    "Step 12: selftest panic (firmware failure -> reset, coil drop) - not run.",
    "Owner observation (click / LED) for the sensor-fault trip of step 9.",
    "CT raw captures with v1.8.0 over Wi-Fi on VIN (quiet bus effect), and GPIO34 tied to the bias midpoint.",
    "CT absolute calibration with a reference load (cal i1 ref) - impossible without a load.",
    "SCT-013-100 burden confirmation (tip-sleeve resistance of the unplugged jack).",
]
json.dump(d, open(p, "w", encoding="utf-8"), indent=2, ensure_ascii=False)
print("filled")
