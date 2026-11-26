"""Quick state-machine bench test over USB serial (no Wi-Fi needed)."""
import json
import sys
import time

import serial

s = serial.Serial("COM7", 115200, timeout=0.3)
s.dtr = False
s.rts = False
time.sleep(0.5)
s.reset_input_buffer()


def send(line: str, wait: float = 0.8) -> list[str]:
    s.write((line + "\n").encode())
    end = time.time() + wait
    out = b""
    while time.time() < end:
        out += s.read(4096)
    return [l for l in out.decode("utf-8", "replace").replace("\r", "").split("\n") if l.strip()]


def status() -> dict:
    # Log lines from other tasks can interleave with the JSON line: retry.
    for _ in range(4):
        for l in send("status", 1.2):
            if l.startswith("{") and '"telemetry"' in l:
                try:
                    return json.loads(l)
                except ValueError:
                    pass
    raise RuntimeError("no telemetry")


def cmd(name: str) -> dict:
    for l in send('json {"v":1,"type":"cmd","id":"b","cmd":"%s"}' % name, 1.2):
        if l.startswith('{"v":1,"type":"ack"'):
            return json.loads(l)
    raise RuntimeError("no ack")


def brief(t: dict) -> str:
    m, c, p = t["measurements"], t["charging"], t["power"]
    return (f"state={c['state']} contactor={c['contactor']} rfid={c['rfid']} grid={p['grid']} backup={p['backup']} "
            f"faults={c['faults']} V={m['voltageV']} I={m['currentA']} P={m['powerW']} E={m['energyWh']} "
            f"f={m['frequencyHz']} PF={m['powerFactor']}")


if __name__ == "__main__":
    print("0 boot      ", brief(status()))
    print("1 start w/o auth ->", cmd("START_CHARGING"))
    print("2 request auth   ->", cmd("REQUEST_AUTHORIZATION"), brief(status()))
    send("rfid deny", 2.0)
    print("3 unknown card   ", brief(status()))
    print("  start ->", cmd("START_CHARGING"))
    send("rfid ok", 2.0)
    print("4 valid card     ", brief(status()))
    print("5 start ->", cmd("START_CHARGING"))
    for k in range(4):
        time.sleep(1.2)
        t = status()
        m = t["measurements"]
        calc = m["voltageV"] * m["currentA"] * (m["powerFactor"] or 0)
        print(f"  t+{(k+1)*1.2:.1f}s", brief(t), f"| V*I*PF={calc:.1f}")
    print("6 stop ->", cmd("STOP_CHARGING"))
    time.sleep(1.0)
    print("  ", brief(status()))
    sys.exit(0)
