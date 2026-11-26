"""Bench check over USB: grid loss while charging must end the session as GRID_LOSS (not FAULT)."""
import json
import time

from serial_bench import brief, cmd, send, status

cmd("REQUEST_AUTHORIZATION")
send("rfid ok", 2.0)
print("start ->", cmd("START_CHARGING"))
time.sleep(4)
print("charging:", brief(status()))
send("grid off", 2.0)
t = status()
print("grid off:", brief(t))
for line in send('json {"v":1,"type":"cmd","id":"s","cmd":"GET_SESSIONS","args":{"limit":1}}', 1.5):
    if '"ack"' in line:
        s = json.loads(line)["data"]["sessions"][0]
        print("last session:", s["id"], s["status"], s["energyWh"], "Wh")
send("grid on", 3.0)
print("grid on:", brief(status()))
