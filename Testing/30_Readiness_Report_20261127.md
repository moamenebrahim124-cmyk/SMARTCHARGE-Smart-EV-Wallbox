# SMARTCHARGE — readiness report (2026-11-27)

Branch `feature/fw-1.7.0-relay-coil-interlock` (GitHub repo mirror; AP password redacted). Nothing was deployed,
published or paid for. Only two firmware images were flashed, each with the owner's approval: the relay-OFF build
1.7.0 and the separate relay bench sketch. The device now runs **1.7.0 relay-OFF** (`build_20261126/fc`).

## Verified on the real hardware
| What | Evidence | Date |
|---|---|---|
| Flash of 1.7.0 relay-OFF; settings (cards, calibration) unchanged (93/93 NVS entries) | `Testing/27_Flash_1.7.0_Section_A_Results.md` | 11-26 |
| Boot: GPIO12 driven LOW first; 5/5 EN resets + 2 USB replugs clean; no click / LED (owner) | same | 11-26 |
| ZMPT on GPIO35 reads NO_AC 0 V with mains off; factor 840.2 REFERENCE kept; grid-loss detection while idle (GRID_LOST → GRID_OFF) | same | 11-26 |
| START / authorization refused without grid; real card → "grid unavailable" (TFT, owner) | same | 11-26 |
| AI-origin gate on the ESP32: `ai-` RESUME → NOT_AUTHORIZED | same | 11-26 |
| CT unplug → CURRENT_SENSOR fault, current null; replug clears | same | 11-26 |
| **Relay chain** GPIO12 → BC547 → relay: clicks + LED on ON / OFF / 5-cycle (1 s / 2 s), OFF at boot, drops on reset, 30 s auto-OFF (owner + serial; mains and coil disconnected) | `Testing/28_Relay_Bench_Test_20261127.md` | 11-27 |
| CT noise after the owner's wiring fix: **24.3 mV RMS (FAIL vs 4 mV)**, ZMPT floor 13.8 mV (OK) | `Testing/27_…` (noise section) | 11-27 |

## Software only (this PC) — not hardware-verified
| Area | Result |
|---|---|
| Firmware host tests (13 suites) | **756/756** checks (`firmware/test/run_all.sh`; also in the repo layout) |
| ESP32 compiles | default relay-OFF 1,386,027 B · CT_NOISE_FILTER=1 1,387,663 B · HOUSE_CT_INSTALLED=1 1,385,959 B (each flag verified in its binary). DEMO / commissioned / simulated profiles compiled on 11-26 |
| CT noise filter (whole-cycle RMS, boot auto-zero, quadrature subtraction, BELOW_NOISE_FLOOR) | `test_ct_noise` 93 checks; **default OFF, not flashed** |
| House CT ready (guarded `cal i2`, GPIO36 checks) | host checks + compile; **not enabled** |
| Bench tools (noise capture, current calibration, ZMPT check, soak logger) | 14 parser tests on real (sanitized) device logs; **not yet run against the device by the owner** |
| Backend | `npm test` 112/112; e2e (simulated wallbox → backend → app HTTP → AI → approved STOP executed) **17/17**; bundle built, local smoke 10/10 |
| Flutter | 368 passed, 3 skipped (e2e skipped without backend), analyze clean; e2e against the local backend over real HTTP **passed**; release APK 1.8.0+10 built (61,111,712 B, sha256 `26126797…0dca`) |
| Edge AI | pytest 70 passed, 1 skipped |
| Defense guide | `docs/DEFENSE_GUIDE.md` — 390 code files |

## Waiting on you (in this order)
1. **CT wiring noise** — target ≤ 4 mV RMS: `python Testing/Bench-Tools/noise_capture.py` (mains off, CT unloaded, note laptop on battery). Fix: direct CT plug, short twisted/shielded lead, 10 µF + 100 nF at the GPIO34 bias, star ground. Optional software mitigation: build with `-DCT_NOISE_FILTER=1` (ask me to flash it).
2. **Physical items** of the commissioning checklist H1–H26: coil and relay ratings, T 2 A coil fuse, T 1 A HLK fuse, snubber, E-stop in the coil line, earth continuity, terminal torque, RCCB Type A test, MCB C25, VA-Protector 22 A, conductors ≥ 25 A.
3. **Mains tests** A4c–A6 and B–D of `Hardware/HARDWARE_TEST_PROCEDURE.md` (DEMO build — flash only with your approval), incl. `zmpt_check.py`, `cal_current.py` with a 2 kW heater and the 30-min `soak_logger.py` run.
4. Sign the checklist; then the commissioned build (your approval) and `Hardware/FIRST_CHARGE_PROCEDURE.md` (10 A → 13 A → 16 A → 20 A).
5. **Backend deploy** when you decide: `Testing/29_Backend_Deploy_20261127.md` (needs your Neon login; check `GEMINI_API_KEY` stays set).
6. **Install APK 1.8.0** on a phone (`Delivery/03_App/SmartCharge-1.8.0.apk`, not in git).
7. Open a pull request for the branch when you are happy with it.

## Known limitations to state in the defense
No control pilot (cannot set the car's current or read its battery); no contactor auxiliary contact (feedback inferred);
the ESP32 cannot see the E-stop; software supervision is not a certified protection; load management needs a house
CT that is not fitted; the CT noise floor currently hides currents below ≈ 3.6 A if the filter is enabled.
