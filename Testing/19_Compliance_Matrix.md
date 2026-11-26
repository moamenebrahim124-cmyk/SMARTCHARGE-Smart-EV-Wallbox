# Compliance Matrix — SmartCharge_Final_Delivery_Prompt §4–§11 (2026-11-17)

Status: **done & verified** · **done-unverified** (built/tested in software, not on hardware/phone) · **partial** · **missing**.
Tags: HW Hardware verified · SW Software verified · SIM Simulator verified · PENDING Pending physical validation.
Source of requirements: the brief's sections as recorded in `PROGRESS.md` plus the compliance-pass checklist of 2026-11-17 (the uploaded brief file itself is not stored on disk).

Hard rules kept in this pass: no write command to the device, no flash, no relay/contactor, no deploy, no DB operation, no cost. Device still runs the verified 1.6.0 build.

## §4 Firmware
| Requirement | Status | Evidence | Action taken (this pass) |
|---|---|---|---|
| Firmware 1.6.0 running, relay HW-disabled | done & verified (HW) | `status` / `meter` read-only; `14_Flash_1.6.0_Verification.md` | — |
| GPIO12 relay vs TFT D0 / strapping | done & verified (SW + HW) — no conflict | `firmware/docs/GPIO_MAP.md`, `test_gpio_map` 9/9 | — |
| Per-channel validity, debounced faults | done & verified (SW + SIM + HW) | `test_channel_validity` 48 | — |
| Voltage calibration | done & verified (HW) 840.2, ±1 % | `21_Calibration_Report.md` | — |
| Current calibration | **missing** (needs known load) | — | documented as PENDING |
| No-load cut-off margin | done — 1.0 A kept by owner decision; limitation recorded | `idle_battery_20261117/SUMMARY.md` | — |
| Welded-contactor detection | done-unverified (SW + SIM; not on device) | `core/WeldedDetector.h`, `test_welded_contactor` 19/19, compile EXIT 0 | **implemented** (was missing) |
| Fault set: OV/UV/OC, sensor, stale, grid loss | done & verified (SW + SIM); real OV/UV/OC PENDING | host suites | — |
| Build ready, not flashed | done | `02_Firmware/compliance_20261117/` (not flashed) | **new build** |

## §5 Flutter app
| Requirement | Status | Evidence | Action taken |
|---|---|---|---|
| Arabic default, visible العربية / English switch, persisted | done & verified (SW) | Settings → Language; `final_delivery_test` | — |
| Arabic on main screens | **partial** (much improved) | QA capture: English strings in Arabic mode down from ≈ 180 to ≈ 60 distinct (main tabs 85 → ≈ 40 per screen); remaining = long paragraphs, dynamic sentences with numbers, technical names | **≈ 330 phrases added**, ~35 files; translation at shared widgets (section headers, tiles, chips, banners, alerts) |
| Arabic on supervisor screens (Mission Control, Edge AI, Demo) | partial | `11_Known_Limitations.md` | documented |
| Light / dark, persisted | done & verified (SW) | `final_delivery_test`; screenshots | — |
| Phone / tablet layouts | done & verified (SW) | QA capture phone 390×844 + tablet 820×1180, overflow check | screenshots regenerated |
| Correct facts on screen | done & verified (SW) | About: MCB bticino FA811C25 (1P, C25) + RCCB A60L (was "Schneider 25 A MCB"); calibration screen no longer says the voltage factor is unverified when no device is connected | **fixed** |
| Loading / offline / empty / error states | done & verified (SW) | dashboard + sessions `SystemNotice`; sessions loading/empty/**error+Retry**; charger offline/fault; assistant offline/not paired; Twin empty | **added** sessions error state + notice |
| Tariff with source and effective date | done & verified (SW) | `tariff_versions.dart`, tariff screen | — |
| Fault notifications incl. sensor faults and welded contactor | done & verified (SW + SIM) | `faultAlertTitle`, `compliance_test` | **named fault titles + CONTACTOR_WELDED** |
| No broken navigation / placeholder screens | done & verified (SW) | `compliance_test` (no `comingSoon`), analyze clean | **removed 4 "coming soon" tiles** |
| Per-sensor telemetry, sessions, RFID, energy/cost | done & verified (SW; RFID HW serial) | existing suites | — |
| App on a real phone | done-unverified | APK built | PENDING install |

## §6 AI assistant
| Requirement | Status | Evidence | Action taken |
|---|---|---|---|
| Gemini when configured, offline parser fallback | done & verified (SW) | `local_intent_test`, `compliance_test` | — |
| Timeouts | done & verified (SW) | 20 s bound in `FallbackIntentSource`; hang + throw tests | **added** |
| Structured + validated responses | done & verified (SW) | `parseIntentResponse`, range checks | — |
| Arabic + English | done & verified (SW) | Arabic/English goal tests | — |
| States its limits: no start without RFID, no GPIO, no charger current, no real SoC, no battery control | done & verified (SW) | `final_delivery_test` (0 AI calls) | — |
| Parser: quantities never read as clock times | done & verified (SW) | `compliance_test` | **bug fixed** ("at 10%" became a 10 o'clock deadline) |

## §7 Digital Twin
| Requirement | Status | Evidence | Action taken |
|---|---|---|---|
| "Make my car ready by 7 AM" (EN + AR) → energy, duration, cost, feasibility, alternatives, assumptions | done & verified (SW + SIM) | `compliance_test` group "ready by 7 AM" | **tests added** |
| SoC always user-entered (never assumed) | done & verified (SW) | assistant asks; `currentSocPct` null until typed | test added |
| What-ifs / sensitivity | done & verified (SW) | Lab "Which input matters most"; twin suites | — |
| Infeasible cases | done & verified (SW) | `assistant_planner_test`, `compliance_test` infeasible case | test added |

## §8 Simulator
| Requirement | Status | Evidence | Action taken |
|---|---|---|---|
| Normal charging, no-load, overcurrent trip, sag/brownout/surge, single-sensor failure, grid loss, comm loss, RFID granted/denied, contactor fault | done & verified (SIM) | `16_Simulator_Guide.md` table | — |
| Welded contactor | done & verified (SIM) | `compliance_test` | **scenario added** |
| Every value labelled SIMULATED; AI never treats SIM as real; no path to hardware | done & verified (SW) | `sim_isolation_test`, `assistant_isolation_test`, frame `origin: SIM` | — |

## §9 Backend
| Requirement | Status | Evidence | Action taken |
|---|---|---|---|
| AuthN/AuthZ on every app/device route | done & verified (SW) | `router_audit.test.js` (20 app routes × missing/forged token → 401) | **test added** |
| Input validation | done & verified (SW) | body limit 256 KB → 413; non-object JSON → 400 | **added** |
| Error handling | done & verified (SW) | 500 → `SERVER_ERROR` without details; 404 | — |
| Env vars, no secrets in repo | done & verified (SW) | `.env.example` placeholders only; scan found only test dummies (`u:p`) | scanned |
| AI + Twin endpoints | done & verified (SW) | planner/assistant/twin suites | — |
| Per-sensor statuses persisted | done & verified (SW) | `sensor_channels.test.js` (jsonb) | — |
| CONTACTOR_WELDED explained, no remote clear | done & verified (SW) | `welded_contactor.test.js` | **added** |
| Deploy | **waiting for owner** (`neonctl auth`) | `18_Backend_Deploy_Final.md`; new bundle | bundle rebuilt |

## §10 Tests — no regression (`10_Test_Report.md`)
Host 301/301 (was 282) · compile EXIT 0, 70 % · Flutter 298 passed / 1 skipped (was 286), analyze clean · backend 98/98 (was 93) · Edge-AI 70 / 1 skipped · bundle smoke 10/10 · QA capture 120 screens, 0 layout errors · APK 1.6.1 EXIT 0.
## §11 Documentation
| Document | File | Status |
|---|---|---|
| System architecture | `09_API_and_Architecture.md` | current |
| Hardware architecture + GPIO | `08_Wiring_and_Safety.md`, `firmware/docs/GPIO_MAP.md` | current |
| Electrical safety boundaries (MCB 1P / RCCB 2P, isolation, cable routing, USB ground loop, welded contactor) | `08_Wiring_and_Safety.md` | current |
| Firmware | `15_Firmware_Audit.md`, `12_Build_and_Deploy.md` | current |
| App | `20_App_Guide.md` | **new** |
| Backend | `09`, `18_Backend_Deploy_Final.md` | current |
| AI architecture | `05_AI_Integration.md` | updated |
| Digital Twin methodology | `06_Digital_Twin_Guide.md` | current |
| Simulator guide | `16_Simulator_Guide.md` | updated |
| Installation + configuration | `17_Installation_and_Configuration.md` | current |
| Testing report | `10_Test_Report.md` | updated |
| Calibration report | `21_Calibration_Report.md` | **new** |
| Known limitations | `11_Known_Limitations.md` | updated |
| Final handoff | `00_FINAL_DELIVERY_REPORT.md` | updated |
| Supervisor demo script | `13_Supervisor_Demo.md` | current |
| Screenshots (AR + EN, light + dark, phone + tablet) | `screenshots_20261117/` | regenerated |
