"""Shared helpers for the SmartCharge bench scripts (serial I/O + parsers).

The parsers are pure functions (unit-tested in tools/tests/test_bench_tools.py).
The serial helpers only send console commands; none of them flashes firmware
or switches the relay.
"""
from __future__ import annotations

import json
import re
import sys
import time
from datetime import datetime
from pathlib import Path

PORT = "COM7"
BAUD = 115200
RESULTS = Path(__file__).resolve().parent.parent / "test_results"

# ---------------------------------------------------------------- parsers

_NOISE = re.compile(
    r"\[noise\]\s+(?P<n>\d+)\s+windows\.\s+V pin\s+(?P<v>[\d.]+)\s+mV rms\s+\(max\s+(?P<vmax>[\d.]+)\)\s+=\s+(?P<vv>[\d.]+)\s+V"
    r"\s+\|\s+I_car pin\s+(?P<i>[\d.]+)\s+mV rms\s+\(max\s+(?P<imax>[\d.]+)\)\s+=\s+(?P<ia>[\d.]+)\s+A"
)
_METER = re.compile(
    r"\[meter\]\s+(?P<ch>V|I_car|I_house)\s+GPIO(?P<pin>\d+)\s+(?P<raw>\S+)\s+state\s+(?P<state>\S+)\s+min\s+(?P<min>-?[\d.]+)\s+max\s+(?P<max>-?[\d.]+)"
    r"\s+mean\s+(?P<mean>-?[\d.]+)\s+mV\s+ac\s+(?P<ac>[\d.nan]+)\s+mV rms\s+->\s+(?P<val>[-\d.nan]+)\s+(?P<unit>[VA])\s+factor\s+(?P<factor>[\d.]+)"
    r"\s+\((?P<cal>[A-Z_]+)\)"
)


def parse_noise(text: str) -> dict | None:
    """Last `[noise] N windows. V pin … | I_car pin …` summary in a console log."""
    m = None
    for m in _NOISE.finditer(text):
        pass
    if not m:
        return None
    g = m.groupdict()
    return {
        "windows": int(g["n"]),
        "v_mv": float(g["v"]), "v_max_mv": float(g["vmax"]), "v_volts": float(g["vv"]),
        "i_mv": float(g["i"]), "i_max_mv": float(g["imax"]), "i_amps": float(g["ia"]),
    }


def parse_meter(text: str) -> list[dict]:
    """All `[meter] V|I_car|I_house GPIOx …` lines as dicts (values in mV / V / A)."""
    out = []
    for m in _METER.finditer(text):
        g = m.groupdict()
        f = lambda k: float(g[k]) if g[k] not in ("nan", "") else float("nan")  # noqa: E731
        out.append({
            "channel": g["ch"], "pin": int(g["pin"]), "raw": g["raw"], "state": g["state"],
            "min_mv": f("min"), "max_mv": f("max"), "mean_mv": f("mean"), "ac_mv": f("ac"),
            "value": f("val"), "unit": g["unit"], "factor": float(g["factor"]), "cal": g["cal"],
        })
    return out


def parse_telemetry(text: str) -> dict | None:
    """Last protocol-v1 telemetry JSON object printed by the `status` command."""
    last = None
    for line in text.splitlines():
        i = line.find('{"v":1,"type":"telemetry"')
        if i < 0:
            continue
        try:
            last = json.loads(line[i:])
        except json.JSONDecodeError:
            continue
    return last


def noise_verdict(noise: dict, limit_mv: float = 4.0) -> tuple[bool, str]:
    """PASS when the CT pin noise RMS is at or below the limit (default 4 mV)."""
    ok = noise["i_mv"] <= limit_mv
    return ok, (
        f"CT pin noise {noise['i_mv']:.2f} mV RMS (max window {noise['i_max_mv']:.2f} mV) "
        f"{'<=' if ok else '>'} {limit_mv:.1f} mV -> {'PASS' if ok else 'FAIL'}"
    )


def pct_error(measured: float, reference: float) -> float:
    return (measured - reference) / reference * 100.0


# ---------------------------------------------------------------- serial

def open_port():
    import serial  # imported here so the parsers work without pyserial

    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, BAUD, 0.2
    s.dtr = False  # never reset the ESP32 from these scripts
    s.rts = False
    s.open()
    return s


def command(cmd: str, seconds: float, port=None) -> str:
    """Send one console command and return everything printed for `seconds`."""
    own = port is None
    s = port or open_port()
    try:
        s.reset_input_buffer()
        s.write((cmd + "\n").encode())
        buf = bytearray()
        end = time.time() + seconds
        while time.time() < end:
            buf += s.read(4096)
        return buf.decode("utf-8", "replace")
    finally:
        if own:
            s.close()


def results_dir(name: str) -> Path:
    d = RESULTS / f"{name}_{datetime.now():%Y%m%d_%H%M%S}"
    d.mkdir(parents=True, exist_ok=True)
    return d


def say(msg: str) -> None:
    print(msg)
    sys.stdout.flush()
