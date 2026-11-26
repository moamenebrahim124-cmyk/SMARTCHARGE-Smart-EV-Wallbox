"""Offline reader for an ESP32 NVS partition dump (e.g. esptool read-flash 0x9000 0x5000).

usage: python nvs_inspect.py <nvs.bin> [--json out.json]

Prints namespace / key / type and values. Values in secret namespaces
(Wi-Fi, cloud) are NOT printed. Used to verify backups before/after a flash.
"""
import json
import struct
import sys

SECRET_NS = {"wifi", "cloud", "nvs.net80211", "phy"}
TYPES = {0x01: "u8", 0x11: "i8", 0x02: "u16", 0x12: "i16", 0x04: "u32", 0x14: "i32", 0x08: "u64", 0x18: "i64",
         0x21: "str", 0x41: "blob", 0x42: "blob_data", 0x48: "blob_idx"}


def parse(data: bytes) -> list[dict]:
    ns_names = {0: ""}
    out = []
    for p in range(0, len(data), 4096):
        page = data[p:p + 4096]
        state = struct.unpack("<I", page[0:4])[0]
        if state in (0xFFFFFFFF,):  # empty page
            continue
        bitmap = page[32:64]
        i = 0
        while i < 126:
            st = (bitmap[i // 4] >> ((i % 4) * 2)) & 3
            if st != 2:  # 2 = written
                i += 1
                continue
            e = page[64 + i * 32: 64 + (i + 1) * 32]
            ns, typ, span, chunk = e[0], e[1], e[2], e[3]
            key = e[8:24].split(b"\0")[0].decode("ascii", "replace")
            raw = e[24:32]
            span = max(span, 1)
            val = None
            if typ in (0x01, 0x11, 0x02, 0x12, 0x04, 0x14, 0x08, 0x18):
                fmt = {0x01: "<B", 0x11: "<b", 0x02: "<H", 0x12: "<h", 0x04: "<I", 0x14: "<i", 0x08: "<Q", 0x18: "<q"}[typ]
                val = struct.unpack(fmt, raw[:struct.calcsize(fmt)])[0]
                if ns == 0:
                    ns_names[val] = key
            elif typ in (0x21, 0x42, 0x41):
                size = struct.unpack("<H", raw[0:2])[0]
                payload = page[64 + (i + 1) * 32: 64 + (i + span) * 32][:size]
                if typ == 0x21:
                    val = payload.split(b"\0")[0].decode("utf-8", "replace")
                elif size == 4:
                    val = round(struct.unpack("<f", payload)[0], 4)  # Preferences putFloat
                else:
                    val = payload.hex()
            if ns != 0:
                out.append({"ns": ns, "key": key, "type": TYPES.get(typ, hex(typ)), "value": val, "chunk": chunk})
            i += span
    for r in out:
        r["ns"] = ns_names.get(r["ns"], f"#{r['ns']}")
    return out


def main() -> None:
    rows = parse(open(sys.argv[1], "rb").read())
    safe = []
    for r in rows:
        v = "<hidden>" if r["ns"] in SECRET_NS else r["value"]
        safe.append({**r, "value": v})
        print(f"{r['ns']:12} {r['key']:16} {r['type']:9} {v}")
    if "--json" in sys.argv:
        json.dump(safe, open(sys.argv[sys.argv.index("--json") + 1], "w"), indent=1)


if __name__ == "__main__":
    main()
