"""Card Directory + config backup / restore over the serial console (Run 5).

FOR THE USER TO RUN ON THE BENCH (it talks to the ESP32 on COM7).

usage:
  python backup_restore.py export [file]     save `backup export` output (default: backup_<date>.txt)
  python backup_restore.py verify <file>     check the CRC / card count of a saved backup (offline)
  python backup_restore.py restore <file>    replay the `backup cfg|cal|card` lines, then `card list`

The backup contains: wallbox config (name, current limit, auto-stop, CT model,
house limit), sensor calibration factors (NVS "sensorcal") and the authorized
RFID cards. NOT included (secrets): Wi-Fi password -> tools/provision_wifi.py;
cloud device secret -> `cloud provision <url> <key>`.

Procedure (see Edge AI/Hardware_BringUp.md): export -> verify -> flash with
PartitionScheme=min_spiffs -> boot -> `card list` -> restore only if data is missing.
"""
import sys
import time
import zlib
from datetime import datetime

PORT = "COM7"
BAUD = 115200


def crc_of(lines: list[str]) -> int:
    """Same CRC-32 chaining as SerialConsole::backupExport (over each data line)."""
    c = 0
    for line in lines:
        c = zlib.crc32(line.encode("utf-8"), c)
    return c


def parse(text: str) -> tuple[list[str], int, int, list[str]]:
    """Returns (restore lines, cards, crc, lines as emitted - the CRC input).

    Firmware 1.6.0 (ArduinoJson 7) printed the cfg/cal lines as bare JSON,
    without "backup cfg " / "backup cal ", and CRC'd them as printed. Such
    lines are accepted by position (first = cfg, second = cal) and get their
    prefix back for restore. Fixed in firmware 1.6.1.
    """
    lines = [l for l in text.replace("\r", "").split("\n") if l.strip()]
    try:
        a = next(i for i, l in enumerate(lines) if l.startswith("BACKUP-BEGIN"))
        b = next(i for i, l in enumerate(lines) if l.startswith("BACKUP-END"))
    except StopIteration:
        raise SystemExit("no BACKUP-BEGIN / BACKUP-END block found")
    emitted, data, legacy = [], [], iter(["backup cfg ", "backup cal "])
    for l in lines[a + 1:b]:
        if l.startswith("backup "):
            emitted.append(l)
            data.append(l)
        elif l.startswith("{"):
            emitted.append(l)
            data.append(next(legacy) + l)
    end = dict(kv.split("=") for kv in lines[b].split()[1:])
    return data, int(end["cards"]), int(end["crc"], 16), emitted


def verify(text: str) -> list[str]:
    data, cards, crc, emitted = parse(text)
    got_cards = sum(1 for l in data if l.startswith("backup card "))
    if got_cards != cards or crc_of(emitted) != crc:
        raise SystemExit(f"BACKUP CORRUPT: cards {got_cards}/{cards}, crc {crc_of(emitted):08x} vs {crc:08x}")
    print(f"backup OK: {cards} card(s), {len(data)} restore lines, crc {crc:08x}")
    return data


def _port():
    import serial  # pyserial

    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, BAUD, 0.2
    s.dtr = s.rts = False  # no reset, normal boot
    s.open()
    return s


def _cmd(s, line: str, wait: float = 1.0) -> str:
    s.write((line + "\n").encode())
    end, out = time.time() + wait, b""
    while time.time() < end:
        out += s.read(4096)
    return out.decode("utf-8", "replace")


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "export":
        path = sys.argv[2] if len(sys.argv) > 2 else f"backup_{datetime.now():%Y%m%d_%H%M%S}.txt"
        with _port() as s:
            time.sleep(0.3)
            text = _cmd(s, "backup export", 3.0)
        open(path, "w", encoding="utf-8", newline="").write(text)
        verify(text)
        print("saved", path)
    elif mode == "verify":
        verify(open(sys.argv[2], encoding="utf-8").read())
    elif mode == "restore":
        data = verify(open(sys.argv[2], encoding="utf-8").read())
        with _port() as s:
            time.sleep(0.3)
            for line in data:
                print(">", line[:60], "...")
                print(_cmd(s, line, 1.0).strip())
            print(_cmd(s, "card list", 1.5))
        print("restore done - reboot the box (power cycle) so calibration factors are reloaded")
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
