# ESP32 GPIO map & GPIO12 finding (2026-11-17)

Board: ESP32-D0WD-V3 devkit (black labels). Source of truth: `src/hal/TftPins.h`, `src/config.h`. Checked by the host test `firmware/test/test_gpio_map` (9 checks) and by compile-time `static_assert`s in `src/ui/DisplayUi.cpp`.

| GPIO | Use | Notes |
|---|---|---|
| 0 | — (BOOT button) | strap, unused |
| 1 / 3 | UART0 TX / RX | serial console |
| 2 | TFT RD | strap (must not be HIGH in download mode); verified boots |
| 4 | TFT WR | |
| 5 | RFID SS | strap (SDIO timing); default pull-up OK |
| 6–11 | SPI flash | never used |
| 12 | **Relay driver (BC547)** | **strap: flash voltage** — must be LOW at reset; 10 kΩ base-GND pull-down; firmware drives LOW first thing in `setup()` |
| 13 | TFT D1 | |
| 14 | TFT D7 | |
| 15 | TFT RS | strap (LOW silences the ROM banner only) |
| 16, 17 | TFT D5, D4 | do not use UART2 |
| 18, 19, 23 | RFID SCK, MISO, MOSI | VSPI |
| 21 | **TFT D0** | moved from GPIO12 in Oct 2026 |
| 22 | RFID RST | |
| 25, 26, 27 | TFT D3, D2, D6 | |
| 32, 33 | TFT RST, CS | |
| 34 | I_ev ADC — SCT-013-100 | ADC1, input-only |
| 35 | V ADC — ZMPT101B | ADC1, input-only |
| 36 | spare (no house CT) | |

## GPIO12 finding
**Question raised:** the device status reports the relay on `gpio12`, and GPIO12 was believed to be TFT D0 and a strapping pin.

**Result: no pin conflict — it is a real assignment, not just a log label, and it is the only user of GPIO12.**
- TFT D0 is **GPIO21**. It was moved off GPIO12 in October 2026 because the powered TFT shield held GPIO12 HIGH at reset (flash at 1.8 V → no boot). No current project document lists D0 on GPIO12 (searched all `.md/.h/.cpp/.ino/.dart`); only historical code comments mention the move.
- `static_assert(!tftUsesStrapGpio12())` and `static_assert(!relayPinConflicts())` stop any build that puts a TFT or RFID signal on the relay pin or GPIO12. `test_gpio_map` checks the full allocation (no duplicates, D0 = 21, GPIO0 and 6–11 unused, sensors on ADC1 input-only pins, relay hardware-disabled by default).
- The strapping risk of GPIO12 is handled in hardware and firmware: 10 kΩ base-to-GND pull-down on the BC547 driver keeps it LOW at reset; `RelayController::begin()` writes LOW before `pinMode(OUTPUT)`; the default build (`RELAY_HW_DISABLED=1`) holds it LOW permanently. Boot robustness was verified on hardware in Oct 2026 (5× EN + 2× power cycle: `strap=OK gpio12_at_boot=LOW`, no click) — **Hardware verified**.
- Residual risk (documented, no change proposed): if the relay module or driver were ever rewired so that something pulls GPIO12 HIGH at reset, the ESP32 would not boot. Keep the 10 kΩ pull-down; never enable an internal pull-up; never connect a module with its own pull-up to GPIO12.

No GPIO was changed. The relay/contactor stage may proceed from a pin-allocation point of view; it still needs its own approved safety plan.
