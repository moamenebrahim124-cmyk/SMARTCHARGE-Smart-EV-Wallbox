"""Minimal protocol-v1 stand-in for the ESP32 (for reproducing app link issues on the PC).

Serves ws://0.0.0.0:8081/ws: hello + 2 Hz telemetry. `suspend` behaviour mirrors the
firmware's `net off <s>`: close WebSocket clients and answer new upgrades with 404.
Usage: python fake_esp32.py <suspend_after_s> <suspend_for_s>
"""
import asyncio
import json
import sys
import time
from http import HTTPStatus

import websockets

SUSPEND_AFTER = float(sys.argv[1]) if len(sys.argv) > 1 else 20
SUSPEND_FOR = float(sys.argv[2]) if len(sys.argv) > 2 else 35
T0 = time.time()
clients: set = set()
seq = 0


def log(m: str) -> None:
    print(f"[{time.time() - T0:6.1f}s] {m}", flush=True)


def suspended() -> bool:
    t = time.time() - T0
    return SUSPEND_AFTER <= t < SUSPEND_AFTER + SUSPEND_FOR


def telemetry() -> str:
    global seq
    seq += 1
    return json.dumps({
        "v": 1, "type": "telemetry", "seq": seq, "ts": 0,
        "device": {"id": "WB-001", "name": "Garage Wallbox", "fw": "fake", "rssi": 0, "uptimeS": int(time.time() - T0),
                   "source": "SIMULATED", "hw": {"measurement": "SIMULATED", "contactor": "SIMULATED", "rfid": "SIMULATED"},
                   "config": {"currentLimitA": 20, "autoStopWh": 0, "ct": "SCT-013-030"}},
        "power": {"grid": True, "backup": False},
        "charging": {"state": "IDLE", "contactor": "OPEN", "rfid": "READY", "faults": []},
        "sensors": {"voltage": "OK", "current": "OK"},
        "measurements": {"voltageV": 230.4, "currentA": 0, "powerW": 0, "energyWh": 0, "frequencyHz": 50.0, "powerFactor": None},
        "session": None,
    })


async def process_request(connection, request):
    if suspended():
        log("upgrade refused (suspended) -> 404")
        return connection.respond(HTTPStatus.NOT_FOUND, "offline\n")
    return None


async def handler(ws):
    log("client connected")
    clients.add(ws)
    await ws.send(json.dumps({"v": 1, "type": "hello", "protocol": 1, "device": {"id": "WB-001"}}))
    try:
        async for msg in ws:
            f = json.loads(msg)
            await ws.send(json.dumps({"v": 1, "type": "ack", "id": f.get("id"), "ok": True, "data": {"sessions": [], "events": []}}))
    except websockets.ConnectionClosed:
        pass
    finally:
        clients.discard(ws)
        log("client disconnected")


async def pusher():
    was = False
    while True:
        s = suspended()
        if s and not was:
            log(f"SUSPEND for {SUSPEND_FOR}s: closing {len(clients)} client(s)")
            for c in list(clients):
                await c.close(1001, "wallbox offline")
        if was and not s:
            log("RESUMED")
        was = s
        if not s:
            frame = telemetry()
            for c in list(clients):
                try:
                    await c.send(frame)
                except websockets.ConnectionClosed:
                    pass
        await asyncio.sleep(0.5)


async def main():
    async with websockets.serve(handler, "0.0.0.0", 8081, process_request=process_request):
        log("fake ESP32 on ws://0.0.0.0:8081/ws")
        await pusher()


asyncio.run(main())
