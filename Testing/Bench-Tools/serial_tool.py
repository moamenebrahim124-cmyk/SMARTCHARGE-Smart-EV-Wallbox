"""Bench helper for the SmartCharge ESP32 serial console.

usage:
  python serial_tool.py log  [seconds] [--reset]   print boot/runtime log
  python serial_tool.py cmd  "<console command>" [seconds]
"""
import sys
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

PORT = "COM7"
BAUD = 115200


def open_port(reset: bool) -> serial.Serial:
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, BAUD, 0.2
    s.dtr = False  # keep GPIO0 high (normal boot)
    s.rts = False
    s.open()
    if reset:  # pulse EN via RTS
        s.rts = True
        time.sleep(0.15)
        s.rts = False
    return s


def pump(s: serial.Serial, seconds: float) -> None:
    end = time.time() + seconds
    while time.time() < end:
        data = s.read(4096)
        if data:
            sys.stdout.write(data.decode("utf-8", "replace"))
            sys.stdout.flush()


def main() -> None:
    mode = sys.argv[1]
    if mode == "log":
        secs = float(sys.argv[2]) if len(sys.argv) > 2 else 10
        with open_port("--reset" in sys.argv) as s:
            pump(s, secs)
    elif mode == "cmd":
        secs = float(sys.argv[3]) if len(sys.argv) > 3 else 2
        with open_port(False) as s:
            time.sleep(0.2)
            s.write((sys.argv[2] + "\n").encode())
            pump(s, secs)


if __name__ == "__main__":
    main()
