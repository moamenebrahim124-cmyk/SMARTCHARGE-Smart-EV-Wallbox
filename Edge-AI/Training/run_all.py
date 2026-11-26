"""Runs the whole Run 3 pipeline in order (reproducible, fixed seeds).

    python training/run_all.py [--skip-download]

1 download_datasets   UCI (+ ACN when ACN_API_TOKEN is set), checksums, provenance
2 prepare_uci         missing values, 1-min grid, daily kWh
3 build_dataset       labeled 1 s frames, splits by time + session
4 train_anomaly       K-means / autoencoder / tree, thresholds, metrics
5 export_c            firmware AnomalyModel.h + AnomalySimStream.h + app replay data
6 train_forecast      monthly forecast + golden vectors
7 export_forecast     backend + app copies of the forecast model
Run 4 (Egypt):
8 open_meteo          Cairo + Paris hourly temperature (Open-Meteo, cached; --offline uses the cache)
9 egypt_load          Egypt-adapted household load model (+ calibration to bills) + Simulator profile
10 build_dataset_egypt Egyptian labeled 1 s dataset
11 train_anomaly_egypt EV-only model v2 (shipped)
12 export_c            re-export firmware/app artefacts from the shipped model
13 train_forecast_egypt + export_forecast_v2   forecast v2 + crossing probabilities
"""
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
STEPS = ["download_datasets", "prepare_uci", "build_dataset", "train_anomaly", "export_c", "train_forecast", "export_forecast",
         "open_meteo", "egypt_load", "build_dataset_egypt", "train_anomaly_egypt", "export_c", "train_forecast_egypt",
         "export_forecast_v2"]

if __name__ == "__main__":
    skip = "--skip-download" in sys.argv
    for s in STEPS:
        if skip and s == "download_datasets":
            continue
        print(f"=== {s}", flush=True)
        subprocess.run([sys.executable, str(HERE / f"{s}.py")], check=True)
