# Firmware Audit — 1.6.0 (2026-11-17)

Tags: **HW** = Hardware verified · **SW** = Software verified (host tests / compile) · **SIM** = Simulator verified · **PENDING** = Pending physical validation.

| Area | Finding | Evidence | Tag |
|---|---|---|---|
| Version on device | `fw 1.6.0`, `hw.relay DISABLED`, `ct SCT-013-100` | read-only `status` 2026-11-17 (`firmware/test_results/status_final_delivery_start.txt`) | HW |
| GPIO allocation / GPIO12 | No conflict. GPIO12 = relay driver only; TFT D0 = GPIO21. See `firmware/docs/GPIO_MAP.md` | `test_gpio_map` 9/9, `static_assert`s, boot test Oct 2026 | SW + HW |
| RFID | Enrolled card → ACCESS_GRANTED, unknown → ACCESS_DENIED with grid present; cards ignored while grid unavailable | serial `[ui] screen …` lines (`mains_checkpoint_20261117/rfid_grid_on.txt`); TFT screens for GRANTED/DENIED **not separately confirmed by the user** | HW (serial) |
| START guard | START needs the `authId` issued at ACCESS_GRANTED (single use, 60 s) | Run 3/7 tests; `StartGuard.h` | SW |
| State machine / STOP | STOP always accepted (also OFFLINE); START/config rejected OFFLINE | `test_comm_link` 36/36 | SW + SIM |
| Relay safety | `RELAY_HW_DISABLED=1`: GPIO12 held LOW; relay forced OFF on blocking faults; min OFF time 2 s | `test_relay_logic` 69/69; `[stat] relay=OFF gpio12=0` | SW + HW |
| Contactor logic | Feedback **inferred** (no auxiliary contact); mismatch → CONTACTOR fault | code review; SIM contactor-fault test | SW + SIM; coil test PENDING |
| Metering / per-channel validity | One bad channel never hides the other; NO_AC / NO_LOAD / FLAT_AT_RAIL … | `test_channel_validity` 48/48; device: V NO_AC with mains off, OK with mains on | SW + HW |
| Voltage accuracy | factor 840.2, 5/5 within ±1 % of 222 V (VA-Protector display as reference) | `mains_checkpoint_20261117/SUMMARY.md` | HW |
| Current accuracy under load | **Not measured** — no reference-load test yet | — | PENDING |
| Fault detection | OV > 253 V, UV pause < 195 V/10 s, overcurrent > limit + 0.5 A for 2 s, sensor faults (debounced), stale measurement, grid loss | host tests (UV 32, channel 48) + SIM | SW + SIM; real OV/UV/OC PENDING |
| Watchdog / recovery | loop watchdog enabled; TFT self-recovery; stack high-water marks reported (anomaly 5340/6144, metering 4876/6144, cloud 11696/12288, rfid 3008/4096, loop 5420/8192 B free) | `[stat] stackFree` on device 2026-11-17 | HW (observed) |
| Welded contactor | **Implemented 2026-11-17 (compliance pass):** current > 4.0 A (and ≥ 2× cut-off) for 5 s while the contactor is commanded OPEN, judged 3 s after opening, valid current channel only → `CONTACTOR_WELDED` (blocking, latched, relay forced OFF, event log). `core/WeldedDetector.h` | `test_welded_contactor` 19/19; compiled, **not flashed**; Simulator scenario | SW + SIM; on device PENDING (flash approval) |

## No-load threshold margin (requested analysis — no change made)

**Configured on the device:** current cut-off **1.0 A** (`cal thr inoise 1.0`, user-approved 2026-11-17). The firmware **default** is 0.4 A. Filter: per-window RMS → median of 3 windows → must stay above the cut-off for 3 consecutive windows; session "no load" completion = filtered current < 0.5 A for 20 s.

| Evidence (mains on, no load, contactor open) | Result |
|---|---|
| Per-window pin noise after the reroute | 5.9–12.4 mV RMS (avg 8.1) → **0.59–1.24 A per window**; `cal noise 60`: avg 7.43 mV, single windows up to 21.7 mV (2.2 A) |
| With the **0.4 A default** | every window is above the cut-off → constant false current (observed 0.55–0.95 A before the 1.0 A setting) → **0.4 A is not usable on this hardware** |
| With **1.0 A**: 10 × `meter` + 30–60 s logs | all NO_LOAD / `I=0.00` |
| With **1.0 A**: 5-min soak, `status` ≈ 1 Hz, 303 samples (laptop **on charger**) | **10/303 = 3.3 % non-zero**, 1.01–1.95 A, isolated (1–2 samples), gaps 2–67 s (`test_results/soak_current_20261117.csv`) |

**Risk:** short false readings of 1–2 A appear about every 30 s at idle. They do not energize anything (relay disabled; energy only counts while energized) and raise no fault, but (1) the app occasionally shows 1–2 A at idle and (2) during a real session the no-load completion timer (20 s below 0.5 A) can be reset by a spike, delaying automatic completion.

**Recommendation (needs your approval, not applied):** raise the cut-off to **2.25 A** (= 3 × the measured 7.43 mV RMS, the value `cal noise` suggested; above the 1.95 A maximum seen in the soak). Cost: currents below 2.25 A read 0 A, so a session ends when the car's taper drops below ~2.25 A. Alternative: keep 1.0 A and repeat the soak with the laptop on battery to separate the USB ground-loop share first.

**Update 2026-11-17 21:00:** battery soak → 12.4 % > 1.0 A (max 3.21 A; ground loop ruled out). **User decision: keep 1.0 A.** Evidence `test_results/idle_battery_20261117/SUMMARY.md`.
