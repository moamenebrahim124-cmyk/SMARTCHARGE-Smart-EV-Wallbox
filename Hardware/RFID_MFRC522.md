# RFID: MFRC522 reader on the ESP32

Status: **implemented and physically validated** on 30 Sep 2026. The test used an
RC522-compatible module (VersionReg `0x18`) with two 13.56 MHz cards (see §9).
Relay, contactor and mains are **not** part of this stage. They stay simulated,
and no GPIO other than the SPI/RST lines below is used.

## 1. Wiring

| MFRC522 pin | ESP32 pin | Notes |
|---|---|---|
| 3.3V | **3V3** | **3.3 V only.** Never 5 V: the module's logic is 3.3 V and 5 V would feed back into the ESP32 GPIOs |
| GND | GND | common ground with the ESP32 |
| SDA / SS | **GPIO 5** | chip select (a boot strapping pin; the module doesn't pull it low at boot, so this is fine) |
| SCK | **GPIO 18** | VSPI clock |
| MOSI | **GPIO 23** | VSPI MOSI |
| MISO | **GPIO 19** | VSPI MISO |
| RST | **GPIO 22** | hard reset, driven by the firmware |
| IRQ | not connected | the firmware polls |

**Power:** the module draws about 13–26 mA, with peaks while its RF field is on.
Keep wires short (< 15 cm). Fit **10 µF + 100 nF across the module's 3.3V/GND,
close to the module**: during validation the module occasionally reset itself
around card activity while Wi-Fi was transmitting (see §8). Keep the module's
antenna away from the ESP32's PCB antenna.

The reader only works with **13.56 MHz ISO 14443A cards** (MIFARE Classic,
Ultralight, NTAG…). 125 kHz cards and fobs (EM4100) are **not** detected.

## 2. Software

| Item | Value |
|---|---|
| Library | `MFRC522` 1.4.12 (miguelbalboa / GithubCommunity), vendored in `firmware/libraries/MFRC522` |
| Driver | `src/hal/Mfrc522RfidReader.{h,cpp}`, implementing the existing `RfidReader` interface |
| Authorization | `src/core/CardDirectory.*` (NVS) + `WallboxController::handleScan()` — unchanged states and events |
| Selection | `RFID_BACKEND` in `src/config.h`: `RFID_MFRC522` (default) or `RFID_SIMULATED` |
| Protocol | unchanged. Additive info only: `device.hw.rfid` = `"MFRC522"`/`"SIMULATED"` in telemetry and `/api/health` |

How the driver works:
- It polls every 80 ms on its own FreeRTOS task, so SPI waits never block the web server.
- It uses WUPA + select + HALT. **One event per card presentation.** The same
  card only triggers again after it has been away from the reader for more than 1 s.
- It hands only the UID to the controller. The controller decides
  AUTHENTICATED / DENIED, and ignores cards in states where a card has no
  meaning (charging, READY, …).
- Every 2 s it checks VersionReg **and** reads back two registers written at
  init. If the module lost its configuration, it re-initializes at once.
  If the reader stops answering, it raises the existing `RFID_READER` fault.
  The app then shows "Card reader unavailable", no card can be authorized, and
  the contactor can't close. It retries every 3 s and recovers automatically.
- Logs show only the last two UID bytes (`..E8:06`).

## 3. Build and flash

`arduino-cli` ships with Arduino IDE 2 (`…\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`).
Run these from `D:\app\firmware`.

Real-reader build (default):

```bash
arduino-cli compile --fqbn esp32:esp32:esp32 --build-path .build/mfrc522 --libraries libraries --output-dir build smartcharge_wallbox
```

```bash
arduino-cli upload --fqbn esp32:esp32:esp32 -p COM7 --input-dir build smartcharge_wallbox
```

Simulated-RFID build, for CI and `tools/e2e_test.py` (no reader needed):

```bash
arduino-cli compile --fqbn esp32:esp32:esp32 --build-path .build/sim --build-property "compiler.cpp.extra_flags=-DRFID_BACKEND=0" --libraries libraries --output-dir build_sim smartcharge_wallbox
```

Keep the two `--build-path` directories separate. Otherwise each switch rebuilds the whole ESP32 core (about 10 min).

## 4. Serial monitor

115200 baud (Arduino IDE Serial Monitor, line ending "Newline"), or `python tools/serial_tool.py log 30 --reset`.

Expected boot output with the reader connected:

```
 RFID: REAL MFRC522 (SPI SS=5 SCK=18 MOSI=23 MISO=19 RST=22)
[rfid] RC522-compatible clone detected on SPI (SS=5 ...), VersionReg=0x18, self-check OK
```

(A genuine NXP chip reports `MFRC522 v2.0 (0x92)` or `v1.0 (0x91)`.)

Without a reader, or with broken wiring:

```
[rfid] ERROR: MFRC522 not detected (VersionReg=0x.., ...). Check 3.3V/GND and SPI wiring, or run `rfid diag`. ...
[event] CRITICAL FAULT_RAISED: Fault: RFID_READER.
```

Useful console commands:

| Command | What it does |
|---|---|
| `rfid diag` | wiring diagnostic (see §7) |
| `card add [label]` | the next card presented within 30 s is **enrolled** (added to the authorized list; it does not authenticate) |
| `card list` | reader model and enrolled cards (masked UIDs) |
| `card del <i>` / `card clear` | remove one card / all cards |
| `json {"v":1,"type":"cmd","id":"1","cmd":"REQUEST_AUTHORIZATION"}` | same as pressing Start in the app |
| `status` | full telemetry frame |

## 5. Expected detection behaviour

| Action | Serial output |
|---|---|
| Card tapped | `[rfid] card detected uid=..E8:06 (4 bytes)` |
| Card left on the reader | nothing more, however long it stays |
| Card removed (> 1 s) | `[rfid] card removed` |
| Card tapped while READY or charging | `[rfid] card ..E8:06 ignored in state READY` |

## 6. Authorized and unauthorized card tests

The easiest route is the guided test, which opens its own prompts:

```bash
python tools/rfid_physical_test.py COM7
```

Manually over the serial monitor:
1. **Unauthorized card:** `card clear`, then the `REQUEST_AUTHORIZATION` json
   command, then tap the card. Expect `RFID_DENIED`, and in `status`
   `"rfid":"DENIED"`, `"state":"AUTH_REQUIRED"`, `"contactor":"OPEN"`.
2. **Enroll:** `card add Owner`, then tap the card. Expect `Card •• xx:yy enrolled for Owner.`
3. **Authorized card:** the `REQUEST_AUTHORIZATION` json command, then tap the
   same card. Expect `RFID_ACCEPTED: Card verified (Owner).` and in `status`
   `"state":"READY"`, `"rfid":"AUTHENTICATED"`. The contactor stays `OPEN`: it
   only closes on an explicit START, and in this build it is simulated anyway.
4. In the app (connected to the ESP32): press **Start charging**, then tap the
   card. The app shows *CARD VERIFIED · Welcome, Owner* → *READY TO CHARGE*.

## 7. Troubleshooting

Run `rfid diag` and read the RESULT line:

| Diagnostic output | Meaning / fix |
|---|---|
| `MISO ... FLOATING` | nothing drives MISO: no 3.3 V, GND missing, or the MISO/SDA wire is open |
| VersionReg `0x00` or `0xFF` at all clocks | no chip answering: power, GND, SDA→GPIO5 |
| Values differ between clocks, or only the slow clocks are stable | wires too long or poor contacts: shorten, re-seat the jumpers |
| `write … MISMATCH` | SCK/MOSI/MISO swapped, or the module isn't an MFRC522 (PN532/RDM6300 use other protocols) |
| `SPI link OK` but no card is detected | the card is 125 kHz (not supported), or it's too far away (< 3 cm for most modules) |
| `WARNING: reader lost its configuration … re-initialised` | the module reset itself: add 10 µF + 100 nF at the module and use short power wires; if it keeps happening, power the module from a separate 3.3 V regulator |
| `ERROR: reader stopped responding` | connection lost: charging can't be authorized until it recovers (automatic retry every 3 s) |

## 8. Known hardware observation: module self-resets

During validation, the RC522 module sometimes **reset itself**. It still
answered, but its registers were back at defaults (`TPrescaler=0x00`), and once
it returned a corrupted `VersionReg=0x45`:
- 4 times during run 1
- 2 times during run 2, plus the one corrupted read

After the jumpers were re-seated, **no reset occurred in 5.5 minutes**. This is
typical of loose breadboard jumpers or dips on the shared 3.3 V rail.

What the firmware does:
- It checks the version, register read-back and antenna state every 2 s.
- A module that lost its configuration is re-initialized at once.
- Garbage or no response raises `RFID_READER`: authorization is impossible, the
  contactor stays open, and it retries every 3 s.
- Card reads can't happen while the chip is unconfigured, so this is fail-safe.

Hardware action before the next stage:
- solder or crimp the connections, or use short Dupont leads
- add 10 µF + 100 nF at the module
- retest

## 9. Validation record (real hardware, 30 Sep 2026)

| Run | Firmware | Result | Folder |
|---|---|---|---|
| 1 | first MFRC522 driver | **7/7 PASS**: reader self-check; unknown card DENIED (START refused, contactor OPEN); held 5.4 s → 1 detection; enrollment; enrolled card → AUTHENTICATED/READY with contactor OPEN 10/10; second card (..23:07) DENIED; safe end state | `test_results/rfid_physical_20260930_115638` |
| 2 | final driver (immediate re-init) | **5/7**. PASS: self-check, unknown card DENIED, enrollment, second card DENIED, safe end state. FAIL (2 step): hold step (card was only on the reader for ~0.6 s: 1 detection, as expected, but it doesn't prove the hold case); authorized-card step (no card seen within 3 min: the card stayed on the reader from the previous step, and the module reset twice) | `test_results/rfid_physical_20260930_125818` |
| 3 (retest after re-seating wires) | final driver + antenna check (**the flashed firmware**) | Enrolled card → `RFID_ACCEPTED: Card verified (Owner)`; card held 9.6 s → **1 detection**; **0 reader resets in 5.5 min**; contactor OPEN. Its step A timed out before the card was tapped; the acceptance was recorded during step B | `test_results/rfid_retest_20260930_131902` |

Across the three runs, every required behaviour was seen at least once on real
hardware: detection, UID read, authorized → AUTHENTICATED, unknown → DENIED,
one event while a card stays on the reader, and no contactor activation.
