# Digital Twin experience: audit and plan (2026-10-25)

## Audit (real codebase)
| Item | Today |
|---|---|
| Twin engine | `cloud/lib/twin.js`: deterministic slot simulation, strategies NOW / WINDOW / CHEAPEST (TOU only), ±uncertainty band, overcurrent + house-headroom violations. Backend-only (needs Internet pairing). |
| Real telemetry | ESP32: V, I, P, session Wh, f, PF, state, contactor, grid, faults, sensors, `hw.measurement` REAL/SIMULATED, `hw.currentCal`, house current (CT or SIMULATED), current limit, auto-stop Wh. |
| User-entered | Battery capacity, km/kWh, charging efficiency, start % per session (Settings → Vehicle, charging screen). |
| Tariff | EgyptERA **tiered monthly** brackets → only a marginal rate; **no time-of-use data** → CHEAPEST must stay unavailable. |
| Reusable UI | `TopDownCar`, `DataBadge`, `provenanceOf`, `estimateCharging`, `MissionControlState` (agent + missions), palette/tokens, `SegmentedTabs`, `AppCard`. |
| State mgmt | `ChangeNotifier` + `AppScope` (no other framework) — kept. |

## Plan
1. **Dart twin engine** (`lib/twin/twin_engine.dart`): a faithful port of `twin.js` so the lab is instant and works offline/unpaired. Consistency is enforced by **shared golden vectors** (`cloud/test/twin_vectors.json`) asserted by both the JS and the Dart test suites. The backend stays authoritative for missions (validate → create mission).
2. **Lab state** (`lib/twin/twin_lab.dart`, ChangeNotifier in `AppServices`): scenario inputs (baseline vs modified), plan comparison, timeline sampling for a scrubber, one-at-a-time sensitivity analysis, deterministic insight cards (`lib/twin/insights.dart`). Inputs survive tab switches.
3. **Energy scene** (`lib/widgets/twin/energy_scene.dart`): 2.5D CustomPainter composition — perspective floor grid, grid node → wallbox → cable → vehicle (reuses `TopDownCar`), particles only when live telemetry shows real power (LIVE) or the scrubbed simulation is charging (SIMULATED style, labelled). Tap regions open detail sheets. Reduced motion → static arrows. No 3D dependency (not worth the APK size / low-end cost).
4. **Twin tab** replaces the "AI" tab: segments **Lab** (scene + inputs + plans + timeline + insights + AI explanation) and **Missions** (existing Mission Control, unchanged). Charging tab hero uses the same scene in live mode.
5. **AI**: "Explain with AI" sends the computed scenario summary to the existing Gemini agent; shown as AI EXPLANATION, degraded card when unavailable. "Validate on backend" creates a mission (existing approval flow). Lab never calls command endpoints.
6. Tests: golden vectors (JS + Dart), timeline/sensitivity, tariff restriction, lab state (inputs → scene state, missing/stale), no command endpoints, AI unavailable/invalid, scene widget; existing suites; analyze; APK.

## Delivered (2026-10-25)
- Bottom-bar tab **"Twin"** (was "AI"): opens the Digital Twin screen — **Lab** (default) and **Missions** (existing Mission Control).
- Lab: energy scene (tap grid / wallbox / cable / vehicle for detail sheets), timeline scrubber + play, SIM readouts (battery, energy, cost, state), plan cards (Start now / Time window / Cheapest hours) with baseline deltas, inputs (capacity, start/target %, efficiency, power source Measured/History/Manual, departure, window), computed insights, sensitivity bars, AI explanation (Gemini, degraded state), "Create mission from scenario" (backend re-simulates; approval flow unchanged).
- Charging tab hero uses the same scene with verified telemetry (particles only for CHARGING + contactor CLOSED + power > 50 W; hollow particles when the meter is simulated).
- Consistency: `cloud/test/twin_vectors.json` (10 vectors) asserted by JS and Dart.
- Not real / approximations: vehicle and wallbox are stylised vector drawings (no 3D model); "2.5D" is painted perspective; house load and time-of-use prices are not available, so those features report UNAVAILABLE.
