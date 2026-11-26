import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "training"))

import pandas as pd  # noqa: E402
import pytest  # noqa: E402

from common import PROCESSED  # noqa: E402


@pytest.fixture(scope="session")
def splits():
    kw = dict(low_memory=False, dtype={"prov_anomaly": str})
    return {s: pd.read_csv(PROCESSED / f"labeled_{s}.csv.gz", **kw) for s in ("train", "val", "test")}
