# From simulation to real hardware

The integration firmware already runs the **real** measurement, control and
communication code. Only the lowest layer — where samples come from and where
the relay command goes — is simulated. Moving to hardware means replacing those
classes; the app, the protocol and everything above `hal/` stay unchanged.

```
                  ┌──────────── unchanged ─────────────┐
 sensors ──► HAL ─► MeasurementEngine ─► WallboxController ─► Protocol v1 ─► Wi-Fi ─► App
 relay   ◄── HAL ◄─────────────────────────┘
          ▲
          └── only this layer changes: Simulated* → real classes (src/hal/AdcSensors.h, RelayController.h, Mfrc522RfidReader.*)
```

| Interface (`src/hal/Interfaces.h`) | Now (simulated) | Later (real) |
|---|---|---|
| `VoltageSensor` | `SimulatedVoltageSensor` | `ZMPT101BVoltageSensor` |
| `CurrentSensor` | `SimulatedCurrentSensor` | `SCT013CurrentSensor` |
| `ContactorController` | `SimulatedContactor` | `RelayContactorController` |
| `RfidReader` | `SimulatedRfid` | **`Mfrc522RfidReader` — done, physically validated** (`RFID_BACKEND`, see `RFID_MFRC522.md`) |
| `PowerSupplyMonitor` | `SimulatedPowerSupply` | `PowerPathMonitor` |

> **Update 2026-11-17 (F11):** the skeleton `src/hal/RealHardware.h` (all pins `-1`, never
> compiled) was removed. The real drivers actually in use are `src/hal/AdcSensors.h`
> (`METER_BACKEND=METER_ADC`: ZMPT101B GPIO35, SCT-013-100 GPIO34), `src/hal/RelayController.h`
> + `RelayContactor.h` (GPIO12, hardware-disabled unless `RELAY_HW_DISABLED=0`) and
> `src/hal/Mfrc522RfidReader.*`. Contactor feedback and the power path stay simulated
> (no auxiliary contact is fitted), so `HW_SIMULATED=0` is rejected with `#error`.
> Per-channel validity and calibration: `Delivery/07_Sensor_Calibration_Guide.md`.

## 1. Voltage: ZMPT101B → conditioning → ESP32 ADC → processing

1. The ZMPT101B module provides galvanic isolation. The ESP32 **never** connects to mains.
2. Conditioning: bias the output to mid-rail (~1.65 V), scale so the peak stays
   within ~0.15–3.1 V at the pin, and add a simple RC anti-alias filter.
3. Use an **ADC1** input; ADC2 cannot be used while Wi-Fi is active.
4. `ZMPT101BVoltageSensor::readInstantVolts()` returns calibrated instantaneous
   volts via `analogReadMilliVolts()`, which applies the chip's eFuse calibration.
5. Processing (unchanged `PowerCalculator`): per 200 ms window of 800 samples at
   4 kHz → DC removal → Vrms, frequency from zero crossings, grid presence
   (`Vrms ≥ 150 V`).
6. Calibrate `cal::kVoltsPerAdcVolt` against a reference meter.

## 2. Current: SCT-013-100 "100A/1V" -> bias -> ESP32 ADC1 -> processing (Run 5)

The box has **one** current sensor: an **SCT-013-100 labelled "100A/1V"** on the EV
charging line, ADC1 **GPIO34** (user-confirmed). There is **no house-main CT**
(`HOUSE_CT_INSTALLED=0`, GPIO36 unused).

1. Variant: **voltage output with an internal burden resistor**, 1 V RMS at 100 A,
   nominal scale **100 A per V RMS** before calibration. **No external burden
   resistor** is fitted or required. The current-output SCT-013-000 (50 mA) is not
   supported; the firmware rejects it as a CT model.
2. Bias: the CT output rides on a mid-supply bias of **~1.65 V** so the AC signal stays
   inside the 11 dB ADC range. Firmware plausibility: window mean 1.40-1.95 V,
   clipping < 150 mV or > 3.1 V.
3. Signal size: at 16-20 A the CT gives only **0.16-0.20 V RMS = 0.45-0.57 V
   peak-to-peak**. ESP32 ADC (12 bit, ~0.8 mV/LSB, eFuse-calibrated
   `analogReadMilliVolts`): noise floor estimated **~0.2-0.3 A RMS** (not measured on this
   board). Mitigation: 800 samples per 200 ms window, per-window midpoint (offset)
   removal, 5-point median despike, median of 3 windows, persistence rule
   (`kCtPersistA` = 0.3 A for 3 windows).
4. Thresholds above the noise floor: CT persistence 0.3 A, no-load 0.5 A, anomaly
   current-while-off 1.0 A. **Accuracy below ~1 A is limited.**
5. One config value: the CT model (`ct` in NVS, default `SCT-013-100`; app Settings ->
   Current transformer / Sensor & calibration). It sets the nominal A/V; a stored
   reference calibration (`cal i1 <A per V>`) overrides it.
6. Processing (unchanged): Irms, **P = mean(v*i)**, S = Vrms*Irms, PF = P/S, energy = integral of P.

## 3. RFID → ESP32 (done)

The MFRC522 on VSPI (SS 5, SCK 18, MOSI 23, MISO 19, RST 22, 3.3 V) is
implemented in `hal/Mfrc522RfidReader.*`. The authorized cards live in
`core/CardDirectory` (NVS), with enrollment via `card add`. It was physically
validated on 30 Sep 2026. Wiring, tests and troubleshooting: `RFID_MFRC522.md`.

## 4. Relay → contactor control

1. The relay switches **only the contactor coil circuit**. The EV current flows
   through the 25 A MCB and the 25 A contactor, never through the relay.
2. `RelayContactorController::begin()` sets the output LOW before enabling it,
   so the contactor stays open at boot.
3. Strongly recommended: wire a contactor **auxiliary contact** to
   `pins::kContactorAux`. The controller then detects welded or non-pulling
   contactors (`CONTACTOR` fault) instead of inferring feedback.
4. The contactor coil is fed from the grid, so on grid loss it drops out
   physically; the firmware additionally opens the relay. This is already
   exercised by test T8.

## 5. Electronics backup

Provide a digital "on battery" signal from the power-path circuit to
`pins::kBackupSense`, or derive it from the charger/UPS module. The app shows
**GRID** and **ELECTRONICS BACKUP** separately. The battery must never be able to
feed the EV outlet.

## 6. Switch-over checklist

1. *(Historical — superseded 2026-11-17, see the note at the top.)* Assign the pins and calibration constants in `RealHardware.h`.
2. In `config.h`, set `HW_SIMULATED 0`. Telemetry then reports `device.source = "REAL"`.
3. In `smartcharge_wallbox.ino`, instantiate the real classes instead of the
   `Simulated*` ones, and pass `nullptr` as `SimulationHooks`. The `/api/*/simulate`
   endpoints then answer 501, and the serial simulation commands are disabled.
4. Bench-test **without mains**, using a signal generator or the ZMPT/SCT
   modules on a low-voltage test transformer. Check Vrms, Irms, PF and
   frequency against a reference.
5. Have mains wiring, the MCB, the contactor, and the relay coil circuit
   designed, installed and checked by a qualified electrician.
6. Re-run `tools/e2e_test.py`. Tests T2–T12 must still pass. Only the
   simulation hooks (RFID/grid/fault injection) are replaced by real actions.
