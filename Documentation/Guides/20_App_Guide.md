# App Guide — SmartCharge 1.6.0 (Flutter, Android)

Tags: **HW** Hardware verified · **SW** Software verified (tests) · **SIM** Simulator verified · **PENDING** Pending physical validation.

## Architecture
| Layer | Folder | Notes |
|---|---|---|
| Models (wire contract) | `lib/models/` | `FaultCode` incl. `CONTACTOR_WELDED`, per-channel `SensorReport`, tariff versions |
| Services | `lib/services/esp32` (local HTTP/WebSocket), `cloud` (Neon backend), `mock`, `physical` (command gate) | REAL-origin commands only through `PhysicalCommandGate`; SIM-origin rejected |
| State | `lib/state/` | `WallboxController` (telemetry, faults, alerts, sessions), `AppSettings` (language, theme, alerts), `CostTracker` |
| Simulator | `lib/simulator/` | virtual wallbox, deterministic (seeded), every frame `origin: SIM` |
| Twin / Assistant | `lib/twin/`, `lib/assistant/` | Twin = deterministic calculation; assistant = Gemini (cloud) → offline parser fallback; plans run only on the Simulator after an approval button |
| UI | `lib/screens/`, `lib/widgets/` | Material 3, light + dark themes, RTL for Arabic |

## Requirements status
| Requirement | Status | Evidence | Tag |
|---|---|---|---|
| Arabic default, English switch in Settings (العربية / English), persisted | done | `l10n.dart` (`AppLanguage.fromCode` → `ar`), Settings → Language; `final_delivery_test` (persists across restart) | SW |
| Arabic on the main screens | **partial, much improved** — ≈ 330 phrases added 2026-11-17; QA capture (Arabic, phone) English strings left: main tabs 85 → ≈ 40 per screen, ≈ 180 → ≈ 60 distinct meaningful strings in total. What remains: long explanatory paragraphs (about, power architecture, settings footers), dynamic sentences with numbers (billing period, forecast, demo step titles) and technical names (ESP32, RFID, SCT-013, MCB) | `compliance_test`; `screenshots_20261117/qa_report.json` (`untranslated_all`) | SW |
| Arabic on supervisor screens (Mission Control, Edge AI, Demo, power architecture) | **partial** — still English | `11_Known_Limitations.md` | — |
| Light / dark themes, persisted | done | Settings → Theme; `final_delivery_test` | SW |
| Phone / tablet layouts | done | QA capture 390×844 and 820×1180, overflow check (`qa_report.json`) | SW |
| Loading / offline / empty / error states | done on main tabs: dashboard + sessions show link/grid notice (`SystemNotice`); sessions loading, empty, error + Retry; charger offline/fault; assistant not-paired/offline; Twin empty | code + QA capture | SW |
| Per-sensor telemetry (V / I separately: OK, NO_AC, NO_LOAD, INVALID …) | done | `sensor_validity_test` | SW + HW |
| Sessions, RFID flow, energy / cost | done | session + RFID tests; device RFID (serial) | SW + HW (serial) |
| Egyptian tariff with source and effective date | done | `lib/models/tariff_versions.dart`, tariff screen; Run 4 tests | SW |
| Fault notifications (in-app), named fault, incl. sensor faults and welded contactor | done | `faultAlertTitle`, `compliance_test` | SW + SIM |
| Background push notifications | not provided (in-app alerts while the app is open) | `11_Known_Limitations.md` | — |
| No placeholder screens / tiles | done — four "coming soon" Settings tiles removed (scheduled charging, push, OTA, remote access) | `compliance_test` | SW |
| Simulator, Digital Twin, AI assistant | done | `16_Simulator_Guide.md`, `06_Digital_Twin_Guide.md`, `05_AI_Integration.md` | SW + SIM |
| On a real phone | **PENDING** — APK built, not installed by me | `03_App/` | PENDING |

## Screenshots
`Delivery/screenshots_20261117/` — rendered by `test/qa/screens_capture_test.dart` (Arabic + English, phone + tablet, light + dark), Simulator data, every screen carries the `SIMULATION MODE` banner where applicable. `qa_report.json` lists layout overflows and any English text left on Arabic screens.
