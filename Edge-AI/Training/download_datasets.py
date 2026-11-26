"""Phase B — download the public datasets reproducibly.

    python training/download_datasets.py            # UCI (+ ACN when ACN_API_TOKEN is set)
    python training/download_datasets.py --verify   # only re-check checksums of what is on disk

B1 UCI Individual Household Electric Power Consumption (id 235)
   Hebrail, G. & Berard, A. (2006). DOI 10.24432/C58K54. License CC BY 4.0.
B2 Caltech ACN-Data (EV charging sessions)
   Lee, Z. J., Li, T., Low, S. H. (2019). ACN-Data: Analysis and Applications of an
   Open EV Charging Dataset. ACM e-Energy '19. https://ev.caltech.edu/dataset
   The API requires a free registration token (env ACN_API_TOKEN). Without it the
   pipeline continues with UCI + SYNTHETIC EV sessions (reported as a blocker).

Each file gets <file>.meta.json: source, URL, license, citation, download date,
sha256, transformation steps. The expected UCI checksum is pinned in
data/raw/CHECKSUMS.json after the first download; later runs must match it.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import RAW, now_iso, sha256, use_os_trust_store, write_meta  # noqa: E402

UCI_URL = "https://archive.ics.uci.edu/static/public/235/individual+household+electric+power+consumption.zip"
UCI_ZIP = RAW / "uci_household_power.zip"
UCI_TXT = RAW / "household_power_consumption.txt"
ACN_URL = "https://ev.caltech.edu/api/v1/sessions/caltech"
ACN_FILE = RAW / "acn_caltech_sessions.json"
CHECKSUMS = RAW / "CHECKSUMS.json"

UCI_META = {
    "source": "UCI Machine Learning Repository - Individual Household Electric Power Consumption (id 235)",
    "url": UCI_URL,
    "doi": "10.24432/C58K54",
    "license": "CC BY 4.0",
    "citation": "Hebrail, G. & Berard, A. (2006). Individual Household Electric Power Consumption [Dataset]. "
    "UCI Machine Learning Repository. https://doi.org/10.24432/C58K54",
    "provenance": "PUBLIC-REAL",
    "content": "One household in Sceaux (near Paris), Dec 2006 - Nov 2010, 1-minute averages. "
    "Not measured at this project's house or with this project's sensors.",
}
ACN_META = {
    "source": "Caltech ACN-Data (EV charging sessions)",
    "url": ACN_URL,
    "license": "ACN-Data terms of use (free registration, research use, citation required)",
    "citation": "Lee, Z. J., Li, T., Low, S. H. (2019). ACN-Data: Analysis and Applications of an Open EV "
    "Charging Dataset. Proc. ACM e-Energy '19.",
    "provenance": "PUBLIC-REAL",
}


def fetch(url: str, dest: Path, headers: dict | None = None) -> None:
    use_os_trust_store()
    req = urllib.request.Request(url, headers={"User-Agent": "smartcharge-edge-ai/1.0", **(headers or {})})
    tmp = dest.with_suffix(dest.suffix + ".part")
    with urllib.request.urlopen(req, timeout=120) as r, open(tmp, "wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)
    tmp.replace(dest)


def load_checksums() -> dict:
    return json.loads(CHECKSUMS.read_text()) if CHECKSUMS.exists() else {}


def download_uci(force: bool = False) -> dict:
    RAW.mkdir(parents=True, exist_ok=True)
    sums = load_checksums()
    if force or not UCI_ZIP.exists():
        print(f"[uci] downloading {UCI_URL}")
        fetch(UCI_URL, UCI_ZIP)
    digest = sha256(UCI_ZIP)
    pinned = sums.get(UCI_ZIP.name)
    if pinned and pinned != digest:
        raise SystemExit(f"[uci] CHECKSUM MISMATCH {UCI_ZIP.name}: {digest} != pinned {pinned}")
    sums[UCI_ZIP.name] = digest
    if not UCI_TXT.exists():
        with zipfile.ZipFile(UCI_ZIP) as z:
            z.extract("household_power_consumption.txt", RAW)
    sums[UCI_TXT.name] = sha256(UCI_TXT)
    CHECKSUMS.write_text(json.dumps(sums, indent=2, sort_keys=True))
    write_meta(UCI_ZIP, {**UCI_META, "downloaded": now_iso(), "transformations": ["none (original archive)"]})
    write_meta(UCI_TXT, {**UCI_META, "downloaded": now_iso(), "transformations": [f"extracted from {UCI_ZIP.name}"]})
    print(f"[uci] ok sha256={digest[:16]}...")
    return {"status": "OK", "sha256": digest}


def download_acn(max_pages: int = 40) -> dict:
    token = os.environ.get("ACN_API_TOKEN", "").strip()
    if not token:
        msg = ("BLOCKED: ACN-Data API requires a registered API token (HTTP 401 without one). "
               "Set ACN_API_TOKEN and rerun; the pipeline uses SYNTHETIC EV sessions meanwhile.")
        print(f"[acn] {msg}")
        return {"status": "BLOCKED", "reason": msg}
    import base64

    auth = {"Authorization": "Basic " + base64.b64encode(f"{token}:".encode()).decode()}
    items, url, page = [], ACN_URL + "?max_results=100&pretty=false", 0
    use_os_trust_store()
    while url and page < max_pages:
        req = urllib.request.Request(url, headers={"User-Agent": "smartcharge-edge-ai/1.0", **auth})
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                body = json.loads(r.read())
        except urllib.error.HTTPError as e:
            return {"status": "BLOCKED", "reason": f"ACN API HTTP {e.code}"}
        items.extend(body.get("_items", []))
        nxt = body.get("_links", {}).get("next", {}).get("href")
        url = ("https://ev.caltech.edu/api/v1/" + nxt) if nxt else None
        page += 1
    ACN_FILE.write_text(json.dumps(items))
    write_meta(ACN_FILE, {**ACN_META, "downloaded": now_iso(), "sessions": len(items),
                          "transformations": [f"first {page} pages of /sessions/caltech"]})
    return {"status": "OK", "sessions": len(items)}


def verify() -> bool:
    sums, ok = load_checksums(), True
    for name, digest in sums.items():
        p = RAW / name
        good = p.exists() and sha256(p) == digest
        ok &= good
        print(f"{'OK ' if good else 'BAD'} {name}")
    return ok and bool(sums)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--verify", action="store_true")
    ap.add_argument("--force", action="store_true")
    a = ap.parse_args()
    if a.verify:
        raise SystemExit(0 if verify() else 1)
    status = {"uci": download_uci(a.force), "acn": download_acn(), "at": now_iso()}
    (RAW / "download_status.json").write_text(json.dumps(status, indent=2))


if __name__ == "__main__":
    main()
