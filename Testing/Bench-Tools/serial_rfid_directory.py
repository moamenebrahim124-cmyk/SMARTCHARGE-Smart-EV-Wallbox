"""Card directory + enrollment (authorization layer), exercised with simulated cards over USB serial.

Works on the RFID_SIMULATED build; the same controller code serves the real MFRC522.
"""
import time

from serial_bench import brief, cmd, send, status

results = []


def check(name, cond, info=""):
    results.append((name, bool(cond)))
    print(f"{'PASS' if cond else 'FAIL'}  {name}  {info}")


def lines_with(lines, *keys):
    return [l for l in lines if any(k in l for k in keys)]


send("card clear", 1.0)
lst = send("card list", 1.0)
check("empty directory after clear", any("0 authorized card(s)" in l for l in lst), lines_with(lst, "authorized"))

cmd("CANCEL_AUTHORIZATION")
cmd("REQUEST_AUTHORIZATION")
send("rfid deny", 2.0)
t = status()
check("unknown card denied", t["charging"]["rfid"] == "DENIED" and t["charging"]["state"] == "AUTH_REQUIRED", brief(t))
check("start refused after denial", cmd("START_CHARGING").get("reason") == "NOT_AUTHORIZED")

out = send("card add Tester", 1.0)
out += send("rfid deny", 2.5)  # same unknown card, now presented during enrollment
check("enrollment event", lines_with(out, "enrolled for Tester"), lines_with(out, "enrolled", "not enrolled"))
t = status()
check("enrollment does not authenticate", t["charging"]["rfid"] != "AUTHENTICATED" and t["charging"]["contactor"] == "OPEN", brief(t))
lst = send("card list", 1.0)
check("directory lists masked UID only", any("..91:C3" in l and "Tester" in l for l in lst) and not any("04:77:10:91:C3" in l for l in lst),
      lines_with(lst, "Tester"))

time.sleep(4.5)  # let the DENIED indication expire
out = send("rfid deny", 2.5)  # enrolled card, wallbox still AUTH_REQUIRED
t = status()
check("enrolled card authenticates", t["charging"]["rfid"] == "AUTHENTICATED" and t["charging"]["state"] == "READY"
      and lines_with(out, "Card verified (Tester)"), brief(t))
check("contactor still open after authentication", t["charging"]["contactor"] == "OPEN")

out = send("rfid deny", 2.5)  # scan while READY: must be ignored, state unchanged
t2 = status()
check("scan while READY ignored", t2["charging"]["state"] == "READY" and lines_with(out, "ignored in state READY"),
      lines_with(out, "ignored"))

cmd("CANCEL_AUTHORIZATION")
cmd("REQUEST_AUTHORIZATION")
send("rfid ok", 2.5)  # simulator's built-in test card (RAM only, RFID_SIMULATED builds)
t = status()
check("simulator test card still accepted", t["charging"]["state"] == "READY", brief(t))
cmd("CANCEL_AUTHORIZATION")

send("card clear", 1.0)
print(f"\n{sum(ok for _, ok in results)}/{len(results)} passed")
