"""Point the ESP32 at the demo backend on this laptop (USB serial, run once).

usage:
  python provision_demo.py                 auto: laptop IP on the ESP32's subnet, port 8787
  python provision_demo.py --port 8787 --ip 10.199.95.247

Requires firmware >= 1.7.2 (accepts http:// to a private LAN address) and start_demo.bat
running. Reads the registration key from demo_data/registration_key.txt (or the
DEMO_REGISTRATION_KEY environment variable). Shows the ESP32's CURRENT cloud setting first
and asks before changing it: provisioning REPLACES it (to go back to the internet backend
later, provision again with its https:// address and registration key).
After provisioning it requests a pairing code (shown on the TFT and printed here) for the app.
Never flashes, never switches the relay.
"""
import argparse
import ipaddress
import os
import re
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

import bench_common as bc

ROOT = Path(__file__).resolve().parents[2]
# working tree (D:/app/demo_data) or GitHub layout (start_demo.bat runs Backend/cloud -> Backend/demo_data)
KEY_FILES = [ROOT / "demo_data" / "registration_key.txt", ROOT / "Backend" / "demo_data" / "registration_key.txt"]


def laptop_ips() -> list[str]:
    """Private IPv4 addresses of this laptop (Windows ipconfig, fallback: hostname lookup)."""
    ips = []
    try:
        out = subprocess.run(["ipconfig"], capture_output=True, text=True, timeout=10).stdout
        ips = re.findall(r"IPv4[^:]*:\s*([\d.]+)", out)
    except Exception:
        pass
    if not ips:
        ips = [a[4][0] for a in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)]
    return [ip for ip in dict.fromkeys(ips) if ipaddress.ip_address(ip).is_private and not ip.startswith("127.")]


def same_subnet(ip: str, esp_ip: str, prefix: int = 24) -> bool:
    return ipaddress.ip_address(ip) in ipaddress.ip_network(f"{esp_ip}/{prefix}", strict=False)


def registration_key() -> str | None:
    k = os.environ.get("DEMO_REGISTRATION_KEY")
    if k:
        return k.strip()
    for f in KEY_FILES:
        if f.exists():
            return f.read_text(encoding="utf-8").strip()
    return None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ip")
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--yes", action="store_true")
    a = ap.parse_args()
    key = registration_key()
    if not key:
        bc.say("No registration key: start start_demo.bat once first (it creates demo_data/registration_key.txt).")
        return 2
    port = bc.open_port()
    try:
        info = bc.command("ip", 2, port)
        m = re.search(r"IP\s+([\d.]+)\s+mode=(\w+)", info)
        if not m or m.group(1) == "0.0.0.0":
            bc.say("The ESP32 is not on Wi-Fi (no IP). Join it to the same Wi-Fi as the laptop first.")
            return 2
        esp_ip, mode = m.group(1), m.group(2)
        if a.ip:
            ip = a.ip
        else:
            cands = [i for i in laptop_ips() if same_subnet(i, esp_ip)]
            if not cands:
                bc.say(f"ESP32 is at {esp_ip} ({mode}) but this laptop has no address in that network. "
                       "Put laptop and ESP32 on the same Wi-Fi.")
                return 2
            ip = cands[0]
        url = f"http://{ip}:{a.port}"
        try:
            urllib.request.urlopen(url + "/api/health", timeout=4).read()
        except Exception:
            bc.say(f"The backend does not answer at {url}/api/health - is start_demo.bat running? "
                   "Windows Firewall: allow Node.js on Private networks.")
            return 2
        status = bc.command("cloud status", 2, port)
        cur = re.search(r"url=(\S*)", status)
        bc.say(f"ESP32 {esp_ip} ({mode}). Current cloud setting: {cur.group(1) if cur else '(none / not shown)'}")
        bc.say(f"New backend: {url}")
        if not a.yes and input("Replace the ESP32's cloud setting with the laptop backend? type 'yes': ").strip().lower() != "yes":
            bc.say("not changed")
            return 1
        out = bc.command(f"cloud provision {url} {key}", 15, port)
        if "provisioned" not in out:
            bc.say("Provisioning did not confirm. Console output:\n" + out[-800:])
            return 1
        bc.say(f"OK: ESP32 now syncs with {url}")
        time.sleep(3)
        pair = bc.command("cloud pair", 12, port)
        code = re.search(r"\b(\d{4}-?\d{4})\b", pair)
        bc.say(f"Pairing code for the app: {code.group(1) if code else '(see the TFT)'}  (valid 10 minutes)")
    finally:
        port.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
