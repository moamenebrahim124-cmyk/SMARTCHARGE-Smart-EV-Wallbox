# Limitations and Future Work

## Data and models
- **Anomalies are synthetic.** No real loose contact, welded contactor or charger fault was recorded; detection rates are on injected episodes only.
- **Normal behaviour is public or modeled:** UCI household (France, 2006–2010) and a MODELED Egyptian household (Cairo ERA5 temperature + assumptions). No Egyptian household was measured. Run 7: the household model is calibrated to **one** real bill (July 2026, 352 kWh) with a single scale factor for base + AC — one point, no validation month; all other monthly kWh are **≈** model output. The anomaly/forecast training data (2021–2025) was not regenerated.
- **EV session shapes are synthetic** (CC-CV model). Caltech ACN-Data was not used: the API needs a token (`ACN_API_TOKEN` not set in Run 3, 4 or 5).
- **Trade-off in model v2:** to meet ≤ 1 false alarm / 10 h on Egyptian normal data, the ML threshold rose and the early overcurrent-creep warning (Run 3: ~4.2 A before 22 A) is gone; creep is now caught by the 21 A rule (~0.8 A margin). The Egyptian test split was evaluated twice (iteration 1 and 2).
- **Forecast:** weather features (CDD/HDD/Ramadan) did not beat linear extrapolation on real consumption data → the baseline ships; crossing probabilities come from modeled error spread.
- Ramadan dates from the Umm al-Qura calendar (±1 day vs Egypt); Fajr convention 19.5° assumed.

## Tariff
- Run 7 decision: the pre-August table reproduces the user's July 2026 bill exactly (462.0 EGP); the current table from 1 Aug 2026 is **≈** (not checked against an official document or a post-August bill). Fixed charges ≈ 35.6 EGP come from one bill. Coded-meter rate for Aug 2026 unknown. Re-verify with the next bill (Bill check).

## Hardware and firmware
- **Sensors uncalibrated** (ZMPT101B and SCT-013-100 on nominal scale); noise floor (~0.2–0.3 A) estimated, not measured; accuracy below ~1 A limited; V/I sampled sequentially (phase skew ≈ 0.6° assumed).
- **Single current sensor:** no house measurement → load management works only in simulation; household kWh in REAL mode only from meter readings the user types.
- **No Control Pilot / Mode-3 communication:** the box cannot read SoC, cannot throttle the car, only switches the outlet. Charger current is set by hand on the portable charger.
- Contactor feedback simulated (no auxiliary contact); relay hard-disabled in the main build; contactor coil test pending (bench).
- Undervoltage (Run 6, decided): pause below **195 V for 10 s**, resume at **≥ 200 V for 30 s** through the normal auto-resume path (stop threshold must stay > 190 V VA-Protector trip). Egyptian evening ~200–210 V charges normally. Implemented and host-tested; **not yet validated on hardware** (no variac test).
- Comm-loss policy (Run 6, decided; Run 7: **STOP always accepted**, only START/resume/config rejected while OFFLINE): the session continues locally; RAM buffer 120 × 16 B (30 min at 15 s, decimated beyond) synced on reconnect. Not persisted across a reboot; not yet validated on hardware.
- Task stack high-water marks are reported (Run 6) but have not been measured on the device yet.
- Edge-AI inference time, heap and stack on the device not measured (not flashed).
- Software protection is not a certified protective function; MCB/RCCB/VA-Protector remain the protection.

## App
- Arabic is default, but older screens (Twin, Sessions, Charger, Assistant, Edge AI, Simulator controls, tariff editor) still show many English strings inside the RTL layout (counts in Results.md §7).
- Android rendering not checked on a phone in Runs 4–5 (screenshots are Flutter test renders with Arial standing in for the system font).
- Live Gemini path never exercised (mocked); `GEMINI_API_KEY` is not set on the function → the assistant uses its manual fallback.
- **Backend not deployed in Run 7**: the Run 7 bundle is built and smoke-tested locally, but the deploy stopped at pre-check 2 (hosting CLI `neonctl` not logged in). Live = deployment #1 (2026-10-13). The app works with it (forecast/bill run offline in the app).

## Future work
0. Owner: `neonctl auth`, then deploy the Run 7 bundle with the commands in `Deploy_Forecast_Endpoint.md` and run the post-deploy checks.
1. Bench bring-up (Hardware_BringUp.md): calibration, noise floor, device inference timing, contactor coil test.
2. Collect REAL sessions + bills → retrain/calibrate (EV-only model, Egypt load model fit).
3. ACN-Data with a token for real EV current shapes.
4. ~~Decide the 207 V lower limit and the comm-loss policy~~ — done in Run 6 (firmware, Simulator, app, docs); validate on the bench (Hardware_BringUp §3, §7).
5. Optional house CT (`HOUSE_CT_INSTALLED=1`) for real load management.
6. Non-intrusive load monitoring (NILM) on the house meter data; Control Pilot (Mode 3) hardware for real current control and SoC.
7. Finish Arabic translation of the remaining screens; verify on Android devices.
