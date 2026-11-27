# Phase 3 low-voltage relay bench test — 2026-11-27

Sketch: `firmware/relay_bench_test/relay_bench_test.ino` (separate bench firmware, NOT the wallbox firmware),
build `firmware/build_relay_bench_20261127/` (274,708 B, `PartitionScheme=min_spiffs`, partition table identical
to fw 1.7.0, app sha256 `6dbf6449…`). Flashed with the owner's approval ("Yes, flash it").

Bench set-up (owner): mains disconnected; contactor coil wires A1/A2 disconnected from the relay contacts;
relay module on a separate 5 V supply with common GND; driver GPIO12 → 1 kΩ → BC547 (10 kΩ base-GND).

"Serial" = real serial output. "Owner" = the owner's answer to the question asked at that step (recorded verbatim
in `observations.txt`).

| # | Step | Expected | Serial | Owner | Result |
|---|---|---|---|---|---|
| R1 | Flash + reset, no command | GPIO12 LOW, relay off | `reset reason: POWERON   GPIO12 at boot: 0 (expected 0)` (`boot.txt`) | relay LED off, no click, module power LED on | PASS |
| R2 | `ON` (15:40:51) | click, LED on | `RELAY ON (command) GPIO12=1`; `STATUS GPIO12=1 relay=ON` (`step2_on.txt`) | "yes" — click heard, LED lit | PASS |
| R3 | 30 s auto-OFF (≈ 15:41:21) | click, LED off | `STATUS GPIO12=0 relay=OFF onCount=1 autoOffs=1` (`step3_off.txt`) | "yes" — click, LED went out | PASS |
| R4 | `ON` 15:41:58 → `OFF` 15:42:01 | click at ON and at OFF, LED ≈ 3 s | `RELAY ON (command) GPIO12=1` / `RELAY OFF (command) GPIO12=0` (`step3b_on_off.txt`) | "yes" — both clicks, LED ≈ 3 s then out | PASS |
| R5 | `CYCLE` 15:42:21 | 5 × (1 s ON / 2 s OFF), 10 clicks | 5 × `RELAY ON (CYCLE n/5) GPIO12=1` / `RELAY OFF … GPIO12=0`, ON 1.004–1.005 s, OFF 2.005 s, `CYCLE done: relay OFF` (`step4_cycle.txt`) | "yes" — 5 LED flashes, 10 clicks | PASS |
| R6 | `ON`, then EN reset (RTS) while ON (15:43:02) | relay drops at reset, stays off | `ON … GPIO12=1` → after reset `GPIO12 at boot: 0`, `STATUS GPIO12=0 relay=OFF` (`step5_reset_while_on.txt`) | "yes" — clicked off, LED out, not back on | PASS |
| R7 | Re-flash fw 1.7.0 relay-OFF build (`build_20261126/fc`, sha256 `a639c97e…`) | boot relay held LOW | flash: bootloader + partitions verified identical, boot_app0 + app written, hashes verified; boot: `[relay] init GPIO12 driven LOW`, `fw 1.7.0`, `RELAY … HW DISABLED`, `[stat] coil out=OFF block=HW_DISABLED`, `gpio12=0` (`reflash_1.7.0.log`, `reflash_boot.txt`) | — | PASS |

**Conclusion:** the GPIO12 → BC547 → relay-module chain switches the relay on command, the relay is OFF at boot and
drops on reset, and the timing is correct — verified on the hardware with the coil and mains disconnected. The relay
contacts' effect on the contactor coil, coil inrush and mains behaviour remain untested (commissioning checklist H1–H17).
GPIO12 voltage and the BC547 collector voltage were not measured with a meter.
The device is back on firmware 1.7.0 with the relay held LOW.
