# Calibration and retraining (when the sensors work)

Model v1 (`anomaly-v1.0.0`, `forecast-v1.0.0`) is trained on public data from another
household (UCI) + synthetic EV sessions + synthetic anomalies. Replace that with this
project's own data as follows. No code changes are needed; only data, re-training and
a version bump.

## 1. Calibrate SCT-013 and ZMPT101B, record the constants

1. Mains present, contactor OFF, a known resistive load (e.g. 2 kW heater) on the EV
   circuit; a reference meter (clamp meter + true-RMS voltmeter) next to the box.
2. Serial console: `meter` shows the raw channel statistics and current factors.
3. Set the factors from the reference readings with `cal v <factor>`, `cal i1 <factor>`,
   `cal i2 <factor>` (stored in NVS "sensorcal"; telemetry then reports
   `hw.currentCal = REFERENCE` instead of `NOMINAL`).
4. Record in `edge_ai/data/calibration.json` (commit it): date, reference instruments,
   factors per channel, the load used, and the measured PF of the resistive load
   (expected ≈ 1.0 — the difference is the V/I phase error: ADC skew + sensor phase).
5. Repeat at 16 A and 20 A charger settings with the car (no reference needed): the
   firmware's Vrms/Irms must match the reference within ±2 %.

Resolved (Run 5, user-confirmed): the EV CT on GPIO34 is the **SCT-013-100 "100A/1V"**
(voltage output, internal burden, nominal 100 A per V RMS; no external burden resistor).
It is the only current sensor — there is no house CT. `cal i1 <A per V>` replaces the
nominal 100 with the reference-derived factor.

## 2. Collect REAL normal data

* Build with `-DANOMALY_SOURCE=1` (REAL data source; auto-pause stays OFF).
* Log the telemetry `anomaly.features` block (1 s) — e.g. extend
  `firmware/tools/serial_tool.py` or record via the app/cloud — to CSV with the columns
  of `data/processed/labeled_*.csv.gz` (`session_id, t, valid, contactor, v, i_ev,
  i_house, p, s, saturated`), `label = normal`, `prov_* = REAL:<site>`.
* 5–10 complete normal charging sessions at 16 A and 20 A (including the end-of-charge
  taper), and several weeks of house-only data (contactor OFF).
* Daily household kWh for the forecast: `date,kwh,valid` CSV from the utility meter /
  prepaid-meter app readings (the box has NO house CT — Run 4); `i_house` stays NaN in REAL frames.
* Anything unusual during collection (tripped breaker, unplugged sensor) → label it or
  drop the session. Never label suspected faults as normal.

## 3. Retrain, re-threshold, bump the version

```bash
cd D:\app\edge_ai
# anomaly model: put own sessions into data/processed (own split by time: oldest
# sessions = train, newest = test; optionally concatenate with the public data)
python training/train_anomaly.py          # writes models/anomaly_model_v1.json + reports
# bump MODEL_VERSION in train_anomaly.py first (e.g. anomaly-v2.0.0-own)
python training/export_c.py               # AnomalyModel.h (+ SIM stream, app replay)
# forecast on own daily kWh (needs >= 3 full months for train/val/test)
python training/train_forecast.py --input data/own_daily.csv --source REAL:own --tag own ^
       --train 2027-01:2027-06 --val 2027-07:2027-08 --test 2027-09:2027-10
python training/export_forecast.py --tag own
```

* Threshold: `train_anomaly.py` picks it on the validation split so alarms on normal data
  stay ≤ 0.5 per 10 h (requirement ≤ 1). With own data this is the most important step:
  uncalibrated public-data thresholds will not fit the real noise floor.
* Change the labels: telemetry `MODEL: PUBLIC+SYNTHETIC DATA` → e.g.
  `MODEL: OWN+PUBLIC DATA`; forecast `TRAINED ON PUBLIC DATA (UCI)` → `TRAINED ON OWN DATA`
  (`forecast_v*.json` "labels").
* Rebuild the firmware (compile only from this pipeline; flashing is a separate,
  explicitly approved hardware step).

## 4. Compare public-data model vs own-data model

Run both models on the same held-out OWN sessions and report:

| metric | public model v1 | own model |
|---|---|---|
| alarms per 10 h on own normal sessions | | |
| episodes detected (synthetic anomalies injected into own sessions) | | |
| forecast MAE (kWh) on own held-out months | | |
| forecast MAE of the naive extrapolation | | |

Keep the public model's numbers in the report; ship the own model only if it is not worse
on false alarms. The detector stays advisory: it never replaces the MCB C25, RCCB 30 mA,
VA-Protector or the emergency stop, and auto-pause (if ever enabled) only goes through
the safety state machine.
