# Test Report — compliance pass (2026-11-17, night)

Logs: `10_Test_Logs/compliance_20261117/`. No test deleted or weakened. **No regression** against the final-delivery baseline.

| Suite | Result | vs baseline | New tests |
|---|---|---|---|
| Firmware host (10 suites) | **301/301** | 282 | `test_welded_contactor` 19 |
| Firmware compile | **EXIT 0**, 1,383,739 B (70 %), RAM 93,888 B | 1,383,279 B | — (+460 B welded detector). Built, **not flashed** |
| Flutter analyze | **No issues found** | clean | — |
| Flutter tests | **298 passed, 1 skipped** | 286 + 1 | `compliance_test.dart` 12 (welded SIM ×3, named notifications, AI timeout + throw fallback, parser quantities ≠ time, Twin 7 AM EN/AR + infeasible, Arabic coverage, no placeholders) |
| Backend `npm test` | **98/98** | 93 | `welded_contactor.test.js` 2, `router_audit.test.js` 3 (20 app routes × missing/forged token → 401; device routes 401; 413 / 400 bodies) |
| Backend bundle smoke | **10/10** (`.deploy/check_compliance.mjs`) | 8/8 | 413 + array-body checks |
| Edge AI pytest | **70 passed, 1 skipped** | same | — |
| QA capture (120 screens: AR/EN × light/dark × phone/tablet) | **0 layout errors, 0 other errors, SIMULATION banner on all 120** | — | `screenshots_20261117/qa_report.json`; Arabic mode: main tabs 85 → 40 English strings per screen |
| Release APK 1.6.1+8 | **EXIT 0**, 57.5 MB, `03_App/SmartCharge-1.6.1.apk`, sha256 `c7ead994d2b120c271b19ff224ec57b34451498f13145bc7a1e463d8c63965c8` | 1.6.0 | debug-key signed, not installed on a phone |

Bugs found and fixed in this pass: (1) offline parser read "battery is at 10%" as a 10 o'clock deadline (test added); (2) a failed sessions refresh threw silently with no error state (error + Retry added); (3) About screen named a Schneider MCB (installed: bticino FA811C25 1P + RCCB A60L 2P); (4) calibration screen claimed the voltage factor was unverified when no wallbox was connected.
Note: one interim Flutter run stalled because of my own shell command (a stray `cat` waiting on input), not the app; re-run clean.

---

# Idle current retest on battery — 2026-11-17 20:59 (read-only)
Evidence `firmware/test_results/idle_battery_20261117/SUMMARY.md`. Laptop on battery (Windows-confirmed), mains on, no load, contactor open, relay OFF, cut-off 1.0 A unchanged.
| | On charger (19:00) | On battery (20:59) |
|---|---|---|
| Filtered readings > 1.0 A | 10/303 = 3.3 % (max 1.95 A) | **28/226 = 12.4 % (max 3.21 A)** |
| Raw windows > 1.0 A | — | 60/238 = 25.2 % (max 3.68 A) |
| Pin noise mV RMS min/avg/max | 5.9 / 8.1 / 12.4 (18:48) | 7.80 / 11.10 / 36.84 |
Result: > 0.5 % → cut-off increase recommended; **user decided to keep 1.0 A** (briefly set to 2.25 A, reverted and read back 1.00 A). Ground loop ruled out as the cause. At 2.25 A, 0.88 % would remain; at 2.5 A, 0.44 %.

---

# Test Report — final delivery run (2026-11-17, evening)

Logs: `10_Test_Logs/final_delivery_20261117/` (copy of `firmware/test_results/final_delivery_20261117/`). No test deleted or weakened. Baselines from the completion run below — **no regression**.

| Suite | Result | vs baseline |
|---|---|---|
| Firmware host tests (9 suites) | **282/282 checks** (`native_tests.log`) | 273 + 9 NEW `test_gpio_map` |
| Firmware compile (min_spiffs) | **EXIT 0**, 1,383,279 B (70 %), RAM 93,864 B (`fw_build.log`) | same size. The binary differs byte-wise only because `FW_BUILD` embeds `__DATE__ __TIME__`; refactor (`hal/TftPins.h`) is behaviour-neutral. **Not flashed** — the device keeps the verified 1.6.0 build |
| Flutter analyze | **No issues found** | clean |
| Flutter tests | **286 passed, 1 skipped** (`flutter_test.log`) | 280 + 6 NEW `final_delivery_test.dart` (AI capability limits EN/AR, language/theme persistence) |
| Backend `npm test` | **93/93** (`cloud_test.log`) | same |
| Backend bundle smoke | `node .deploy/check_final.mjs` **8/8** | new bundle `fn_final_20261117` |
| Edge AI pytest | **70 passed, 1 skipped** (`edge_ai_pytest.log`) | same |

Note: the first Flutter run aborted with "There is not enough space on the disk" (C: temp full; log kept as `flutter_test_diskfull_aborted.log`). Re-run with TEMP on D: → result above.

Not re-run in this phase: release APK build (the delivered APK predates the capability-limit answers — see `00_FINAL_DELIVERY_REPORT.md`).

---

# Test Report — 2026-11-17 (full completion run)

All logs: `Delivery/10_Test_Logs/` (copies of `firmware/test_results/fullcompletion_20261117/`). No test was deleted or weakened; no expectation was changed.

## Executed
| Suite | Command | Result |
|---|---|---|
| Firmware host tests (8 suites) | `cd firmware/test && bash run_all.sh` | **PASS 273/273 checks** — channel_validity 48 (NEW) · ct_config 10 · comm_link 36 · undervoltage 32 · load_manager 20 · relay_logic 69 · power_calc 7 (with bench window) · anomaly 51 (with SIM stream; C == Python) |
| Firmware compile (main, min_spiffs) | arduino-cli compile (see `12_Build_and_Deploy.md`) | **EXIT 0**, 1,383,279 B (70 %), RAM 93,864 B. First attempt failed (string literal broken by my console patch) → fixed → rebuilt |
| Flutter analyze | `flutter analyze` | **No issues found** (one unused import in my new test fixed, re-run clean) |
| Flutter tests | `flutter test` | **280 passed, 1 skipped** (skip = visual-QA capture tool, as before). NEW: `sensor_validity_test.dart` 6, `local_intent_test.dart` 7 |
| Backend | `cd cloud && npm test` | **93/93** (NEW `sensor_channels.test.js` 3) |
| Edge AI | `cd edge_ai && python -m pytest -q tests` | **70 passed, 1 skipped** (slow full-retrain test; needs `EDGE_AI_SLOW=1`) |
| API contract (firmware ↔ backend ↔ app) | per-channel frames decoded on all three sides (app codec test, backend normaliser test, firmware state names asserted in host test) | PASS |
| Release APK | `flutter build apk --release --dart-define=WALLBOX_HOST=192.168.4.1 --dart-define=CLOUD_URL=<live>` | **EXIT 0**, 57.2 MB, sha256 `b352218ae0bf9b17a554777f8bf9fe73724fa08881d24c6d418cf52e6d71e45d` |
| Device, read-only | `status`, `cal ?`, `meter`, passive 22 s log | captured (finding: ghost V 41–53 V / I 7–8 A with mains off, DEMO build on device) |

## Tests for the confirmed defects
| Finding | Test |
|---|---|
| F1 one sensor bad keeps the other | `test_channel_validity` (F1 block), `sensor_validity_test` (codec + Simulator, both directions), `sensor_channels.test.js` |
| F2 app decodes INVALID + reason | `sensor_validity_test` group F2 |
| F3 no-AC → `NO_AC` | `test_channel_validity` F3 block (13 V and 53 V ghosts) |
| F4 current cut-off | NO_LOAD state + config consistency checks |
| F5 flat at rail → fault | `test_channel_validity` F5 block |
| F6 fault flags reachable | `test_channel_validity` debounce block (8 windows raise, 8 clear, alternating never latches) |
| F7 CT model visible/resettable | telemetry `detail.current.model`; `cal ct reset` (compile-verified; device already SCT-013-100) |
| Calibration guards | `test_channel_validity` guard block (clipping, midpoint, no/too small signal) |

## Not executed (blocked) — exact reason
| Item | Blocked by |
|---|---|
| Firmware 1.6.0 on the device, end-to-end with real sensors | flashing not authorized |
| Voltage calibration ±1 % | mains checkpoint (user) |
| Current calibration ±2 % | known-load checkpoint (user) + noise F9 |
| Neon branch migration test | no migration needed; no DB operation authorized/required |
| Backend deploy / live smoke | owner deploy (`neonctl auth`) |
| APK on a phone / Arabic rendering | phone not in the loop |
| E2E app ↔ ESP32 (integration_test.py) | needs the flashed firmware and the user at the bench |
