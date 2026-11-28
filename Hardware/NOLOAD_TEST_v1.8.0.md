# SMARTCHARGE v1.8.0 — no-load contactor test (owner-performed)

Scope: RFID tap → relay ON → contactor coil closes (audible) → stop → relay OFF → contactor opens.
Contactor outputs 2/4 are **disconnected**; no outlet, no EV charger. This build is **not an EV charger**
and nothing in it may be presented as charging.

A qualified electrician is recommended. The owner energizes mains and makes every physical observation;
Claude only reads the serial log and records what the owner reports.

**Stop immediately** (switch the MCB OFF) on any unexpected voltage, heating, smell, noise, or a
protective-device trip (RCCB, MCB, VA-Protector).

## Hardware as stated by the owner

| Item | Part |
|---|---|
| Contactor | POTRIC PCH8-40/20, 230 V AC coil, AC-7a 40 A |
| RCCB | Gema A60L 2P 63 A 30 mA **Type AC** (limitation: not Type A / no DC-fault detection) |
| MCB | bticino FA811C25, C25 |
| Supply monitor | VA-Protector |
| Coil wiring | relay COM → VA-Protector OUT L; relay NO → A1; A2 → VA-Protector OUT N |
| Main poles | contactor 1 = L, 3 = N; outputs 2 / 4 empty |
| Not fitted | coil snubber (RC/varistor), 2 A coil fuse, emergency stop |
| Sensors | SCT-013-100 on GPIO34, ZMPT101B on GPIO35 |
| Board | ESP32-D0WD-V3 rev 3.1, 4 MB flash, CP210x on COM7 (read with esptool 2026-11-28) |

GPIO12 strapping (read with espefuse 2026-11-28): `XPD_SDIO_FORCE = 0`, so GPIO12 still selects the
flash voltage at reset (HIGH → 1.8 V → boot failure). Flash voltage read back as 3.3 V. The 10 kΩ
pull-down on the BC547 base keeps GPIO12 LOW at reset. Optional permanent fix (irreversible, owner's
decision, not done): `espefuse set-flash-voltage 3.3V`.

## Continuity (mains OFF, owner's multimeter) — fill in

| Pair | Expected | Owner's result |
|---|---|---|
| A2 – 3 (N) | continuity (both on VA-Protector OUT N) | ___ |
| A1 – A2 | coil resistance (hundreds of Ω for a 230 V coil) | ___ |
| 1 – 3 | open (no short L–N through the poles) | ___ |
| COM – 1 | continuity (both on VA-Protector OUT L) | ___ |

## Steps (one at a time; report each result before the next)

| # | Action (owner) | Expected | Evidence |
|---|---|---|---|
| 1 | Mains OFF. Confirm outputs 2/4 empty, enclosure closed. | — | owner |
| 2 | ESP32 on USB, mains still OFF. Claude reads boot log. | banner `SMARTCHARGE v1.8.0 … NO-LOAD CONTACTOR TEST`, `GPIO12 driven LOW`, relay `ENABLED GPIO12 (NO-LOAD TEST …)`, TFT header "SMARTCHARGE v1.8.0" (normal screen, no disclaimer text — owner 2026-11-28) | serial + owner (TFT) |
| 3 | Mains ON (MCB, RCCB, VA-Protector). Watch/listen during the VA-Protector start delay and ESP32 boot. | **no** contactor click; relay LED off | owner |
| 4 | Press ESP32 EN (reset) twice. | no click, no relay LED during reset | owner + serial `RESET reason` |
| 5 | 5 V rail at the relay module VCC–GND with a multimeter, idle. | ≥ 4.75 V | owner |
| 6 | Tap an authorized card once and take it away (the card is verified for 1.2 s; a stop tap within 3 s of START is ignored). | `[relay] COIL ON GPIO12=HIGH`, one contactor click, TFT "CONTACTOR ON" | serial + owner |
| 7 | While ON: 5 V at relay module VCC–GND. | ≥ 4.75 V | owner |
| 8 | Tap the same card (stop). | `COIL OFF … LOGIC_OFF`, release click, TFT "CONTACTOR OFF" | serial + owner |
| 9 | Wait ≥ 30 s (minimum OFF time). Tap card → ON. Then serial `selftest sensorfault`. | `[selftest] sensorfault: coil OFF after N ms (PASS …)` with N ≤ 2000, release click | serial + owner |
| 10 | Serial `status` / `[stat]` line. | `guardTrips=0` | serial |
| 11 | Optional (watchdog): after ≥ 30 s, tap → ON, serial `selftest hang`. | `guard dropped coil after ≈2000 ms`, release click, then WDT reset, no click during reboot | serial + owner |
| 12 | Optional (firmware failure): tap → ON, serial `selftest panic`. | reset, coil drops, no click during reboot | serial + owner |
| 13 | Mains OFF. | — | owner |

Behaviour of the final build (5th flash, sha256 0a8fe474…): the card tap itself starts (same START checks as the app);
the granted card tapped again in READY retries START; the "no current for 20 s" session end is disabled (outputs are empty);
the session ends by the same card, the 60 s auto-stop, or a fault. START is refused for 30 s after any stop or reset.

Results are recorded only from the owner's report and the serial log, in
`firmware/test_results/flash_1.8.0_20261128/RESULTS.md`.
