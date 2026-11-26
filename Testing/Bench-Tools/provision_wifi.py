"""Store Wi-Fi credentials on the SmartCharge ESP32 (over USB serial).

The password is typed here, sent once to the ESP32 and kept only in the
ESP32's NVS flash. It is not written to any file or log on this computer.

usage:  python provision_wifi.py            (defaults to COM7)
        python provision_wifi.py COM5
"""
import getpass
import sys
import time

import serial

port = sys.argv[1] if len(sys.argv) > 1 else "COM7"
ssid = input("Wi-Fi network name (SSID) [iPhone]: ").strip() or "iPhone"
password = getpass.getpass("Wi-Fi password (hidden): ")
if '"' in ssid or '"' in password:
    sys.exit('Double quotes (") are not supported in SSID/password by this tool.')

s = serial.Serial(port, 115200, timeout=0.3)
s.dtr = False
s.rts = False
time.sleep(0.5)
s.reset_input_buffer()
s.write(f'wifi "{ssid}" "{password}"\n'.encode())
password = None  # drop from memory

print("Sent. Waiting for the ESP32 to reboot and join the network...")
end = time.time() + 30
buf = ""
while time.time() < end:
    buf += s.read(4096).decode("utf-8", "replace")
    for line in buf.splitlines():
        if "[wifi] CONNECTED" in line:
            print(line.strip())
            print("\nSUCCESS - the ESP32 is on the network. You can close this window.")
            sys.exit(0)
        if "could not join" in line:
            print(line.strip())
            print("\nFAILED to join. Check the password / that the hotspot is on and 2.4 GHz"
                  " ('Maximize Compatibility' on iPhone). Run this script again.")
            sys.exit(1)
print("No confirmation within 30 s. Run this script again or check the hotspot.")
sys.exit(1)
