# SmartCharge edge AI (Run 3)

Anomaly detection that runs **on the ESP32** (advisory) + a monthly consumption
forecast (backend/app). Normal behaviour comes from **public data measured at another
household** (UCI) and **synthetic** EV sessions; anomalies are **synthetic**. Nothing
here is validated against real electrical faults or this project's sensors.

```
data/raw/          downloads + CHECKSUMS.json + *.meta.json (gitignored, re-download with the script)
data/processed/    cleaned UCI, daily kWh, labeled 1 s datasets (+ meta)
training/          pipeline scripts (run_all.py runs them in order)
models/            anomaly_model_v1.json, forecast_v1.json, forecast golden vectors
reports/           metrics, build logs, expected SIM-stream output
tests/             pytest suite (data, features/rules, C<->Python parity, models)
FEATURES.md        feature definitions + ADC phase-skew note
CALIBRATION_AND_RETRAINING.md
```

## Run

```bash
pip install numpy pandas scikit-learn pytest truststore
python training/run_all.py                 # download -> ... -> export (fixed seeds)
python -m pytest -q tests                  # EDGE_AI_SLOW=1 adds the full-retrain check
```

The ACN-Data step needs a free API token: set `ACN_API_TOKEN`. Without it the EV
session shapes are SYNTHETIC (recorded in `data/raw/download_status.json` and in every
dataset's metadata).

## Outputs used elsewhere

| file | consumer |
|---|---|
| `firmware/.../src/anomaly/AnomalyModel.h` | ESP32 detector (generated) |
| `firmware/.../src/anomaly/AnomalySimStream.h` | ESP32 SIM data source (generated) |
| `smartcharge/lib/edge_ai/sim_replay_data.dart` | app Edge-AI screen replay (generated) |
| `smartcharge/lib/forecast/forecast_model.dart`, `cloud/lib/forecast_model.js` | forecast ports (generated) |
| `smartcharge/lib/simulator/uci_house_profile.dart` | Simulator "UCI household" house profile (generated) |

## Credits

* Hebrail, G. & Berard, A. (2006). Individual Household Electric Power Consumption.
  UCI Machine Learning Repository. https://doi.org/10.24432/C58K54 — CC BY 4.0.
* Lee, Z. J., Li, T., Low, S. H. (2019). ACN-Data: Analysis and Applications of an Open
  EV Charging Dataset. ACM e-Energy '19. https://ev.caltech.edu/dataset (not used in v1:
  access token required).
