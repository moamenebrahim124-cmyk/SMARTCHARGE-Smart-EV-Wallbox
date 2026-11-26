"""MFRC522 build, reader absent/unresponsive: authorization and charging must be impossible."""
from serial_bench import brief, cmd, send, status

t = status()
print("boot         :", brief(t), "| rfid backend:", t["device"].get("hw", {}).get("rfid"))
print("request auth :", cmd("REQUEST_AUTHORIZATION"))
print("after request:", brief(status()))
print("start        :", cmd("START_CHARGING"))
print("sim card hook:", [l for l in send("rfid ok", 1.0) if l.startswith(("OK", "ERR"))])
t = status()
print("final        :", brief(t))
ok = (t["charging"]["contactor"] == "OPEN" and t["charging"]["state"] in ("IDLE", "AUTH_REQUIRED")
      and "RFID_READER" in t["charging"]["faults"] and t["charging"]["rfid"] == "ERROR")
print("FAIL-SAFE:", "PASS" if ok else "FAIL")
cmd("CANCEL_AUTHORIZATION")
