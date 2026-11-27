# First vehicle charge — procedure (Mode 2 charger, ~10 A first, then 16–20 A)

**Only start this after ALL of these are true** (otherwise stop here):

| Prerequisite | Where |
|---|---|
| Hardware test procedure sections A–D passed (incl. C8 E-stop, C9 RCCB test, D5 30-min soak) | `HARDWARE_TEST_PROCEDURE.md` |
| Commissioning checklist H1–H26 measured and **signed** by a qualified person | `RELAY_CONTACTOR_COMMISSIONING.md` |
| CT noise `PASS` (≤ 4 mV RMS) and current calibration `PASS` (±5 %) | `tools/noise_capture.py`, `tools/cal_current.py` |
| ZMPT check `PASS` (±1 %) | `tools/zmpt_check.py` |
| Commissioned build compiled with `-DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1` and flashed **with the owner's approval** | checklist §3 |
| Second person present, IR thermometer or at least hand-touch checks, fire extinguisher (CO₂) nearby, E-stop reachable | — |

The wallbox has **no control pilot**: it cannot tell the car how much current to draw. The current is set
on the **Mode-2 charger** itself; the wallbox only switches the supply and supervises it
(overcurrent trip at `currentLimitA + 0.5 A` for 2 s, latched).

## Step 1 — 10 A, 30 min, fully supervised
1. Set the Mode-2 charger to **10 A** (or its lowest setting ≥ 6 A).
2. Set the wallbox limit just above it: app Settings → Current limit **11 A**
   (or serial `json {"v":1,"type":"cmd","id":"lim11","cmd":"SET_CONFIG","args":{"currentLimitA":11}}`).
3. Start the logger: `python firmware/tools/soak_logger.py --minutes 30 --note "first charge 10 A"`.
4. Plug the charger into the wallbox outlet and into the car; tap the card; press START in the app.
5. Expect within 30 s: contactor pulls in, `CHARGING`, current 9–10.5 A, power ≈ 2.1–2.4 kW, PF ≥ 0.95.
6. Every 5 min: touch/IR-check contactor, outlet, plug, the charger's plug and cable, MCB/RCCB/VA-Protector
   terminals. **Abort** (card tap → STOP; if no reaction: E-stop; then RCCB OFF) on any of:
   - anything hot to the touch (> ≈ 50 °C), smell, discoloration, buzzing contactor;
   - current above 10.5 A or unstable by more than ±1 A;
   - any wallbox fault, or the Mode-2 charger reporting an error;
   - RCCB / MCB / VA-Protector trip.
7. After 30 min: card tap → STOP. Expect contactor OFF < 1 s, session `STOPPED_BY_USER`, energy ≈ 1.1–1.2 kWh.
8. Isolate (RCCB OFF + plug removed), re-check terminal torque (H22). Keep `soak_<date>/summary.md`.

## Step 2 — 13 A, 30 min
Repeat Step 1 with charger **13 A** and wallbox limit **14 A**. Same checks and abort criteria
(current 12–13.5 A, ≈ 2.8–3.1 kW).

## Step 3 — 16 A, 60 min
Charger **16 A**, wallbox limit **17 A**. Logger `--minutes 60`. Current 15–16.5 A, ≈ 3.5–3.8 kW.
Contactor, terminals and plug must stay only warm. Re-check terminal torque afterwards.

## Step 4 — 20 A (only if everything is rated for it)
Only if: conductors verified ≥ 25 A (H6, e.g. ≥ 4 mm² Cu), the outlet/plug is rated ≥ 20 A continuous,
the Mode-2 charger supports 20 A, and Steps 1–3 stayed cool. Charger **20 A**, wallbox limit **20 A**
(`kMaxCurrentLimitA` is 25 A; the VA-Protector trips at 22 A). Logger `--minutes 60`.
Otherwise stay at 16 A for normal use.

## After the first charges
- Normal use: keep the wallbox limit ≈ 1 A above the charger setting.
- The commissioned build stops a session cleanly after **24 h** of continuous charging (backstop 24 h + 2 min).
- Mains interruption: the session ends (`GRID_LOSS`) and never restarts by itself — tap the card again.
- **E-stop limitation:** the ESP32 cannot see the E-stop. After pressing it, end the session (card tap)
  before releasing it, or the contactor pulls in again while the session is still running
  (it ends by itself after 20 s without current). A future revision can wire an E-stop auxiliary
  contact to a spare input.

## Record
| Step | Date/time | Charger A | Wallbox limit A | I measured A | P kW | kWh | Max temp / notes | Result |
|---|---|---|---|---|---|---|---|---|
| 1 | | 10 | 11 | | | | | |
| 2 | | 13 | 14 | | | | | |
| 3 | | 16 | 17 | | | | | |
| 4 | | 20 | 20 | | | | | |
