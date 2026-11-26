"""SmartCharge end-to-end acceptance test:  Flutter app (emulator) <-> Wi-Fi <-> REAL ESP32.

Runs unattended once the PC is on the ESP32's Wi-Fi. For every test it records
the ESP32's own state (REST / WebSocket / serial), what the app shows (Android
accessibility tree) and a screenshot, then writes results.json + results.md.

usage:  python e2e_test.py            (ESP32 at 192.168.4.1, serial COM7)
"""
from __future__ import annotations

import datetime as dt
import json
import os
import re
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

import serial
import websocket

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

ESP = os.environ.get("ESP_HOST", "192.168.4.1")
BASE = f"http://{ESP}"
COM = os.environ.get("ESP_COM", "COM7")
ADB = r"C:\Users\dwida\AppData\Local\Android\sdk\platform-tools\adb.exe"
PKG = "com.smartcharge.smartcharge"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "test_results",
                   dt.datetime.now().strftime("run_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)

results: list[dict] = []
T0 = time.time()


def log(msg: str) -> None:
    line = f"[{time.time() - T0:7.1f}s] {msg}"
    print(line, flush=True)
    with open(os.path.join(OUT, "runner.log"), "a", encoding="utf-8") as f:
        f.write(line + "\n")


# ───────────────────────── ESP32: HTTP / WS / serial ─────────────────────────

def http(method: str, path: str, body: dict | None = None, timeout: float = 4.0) -> tuple[int, dict | None]:
    data = json.dumps(body).encode() if body is not None else (b"" if method == "POST" else None)
    req = urllib.request.Request(BASE + path, data=data, method=method, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"null")
        except Exception:
            return e.code, None
    except Exception:
        return 0, None


def status() -> dict:
    code, j = http("GET", "/api/status")
    if code != 200 or not j:
        raise RuntimeError(f"/api/status failed ({code})")
    return j


def brief(t: dict) -> str:
    m, c, p = t["measurements"], t["charging"], t["power"]
    return (f"state={c['state']} contactor={c['contactor']} rfid={c['rfid']} grid={p['grid']} backup={p['backup']} "
            f"faults={c['faults']} V={m.get('voltageV')} I={m.get('currentA')} P={m.get('powerW')} "
            f"E={m.get('energyWh')} f={m.get('frequencyHz')} PF={m.get('powerFactor')}")


def wait_esp(pred, timeout: float = 8.0, interval: float = 0.4) -> tuple[bool, dict | None, float]:
    t0 = time.time()
    last = None
    while time.time() - t0 < timeout:
        try:
            last = status()
            if pred(last):
                return True, last, time.time() - t0
        except Exception:
            pass
        time.sleep(interval)
    return False, last, time.time() - t0


class SerialLog:
    """Keeps COM7 open for the whole run: logs everything, sends console commands."""

    def __init__(self) -> None:
        self.lines: list[str] = []
        self.ok = False
        try:
            self.s = serial.Serial()
            self.s.port, self.s.baudrate, self.s.timeout = COM, 115200, 0.2
            self.s.dtr = False
            self.s.rts = False
            self.s.open()
            self.ok = True
            threading.Thread(target=self._pump, daemon=True).start()
        except Exception as e:
            log(f"serial unavailable: {e}")

    def _pump(self) -> None:
        buf = ""
        with open(os.path.join(OUT, "esp32_serial.log"), "a", encoding="utf-8") as f:
            while True:
                try:
                    buf += self.s.read(4096).decode("utf-8", "replace")
                except Exception:
                    time.sleep(0.5)
                    continue
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    line = line.rstrip("\r")
                    self.lines.append(line)
                    f.write(f"[{time.time() - T0:7.1f}s] {line}\n")
                    f.flush()

    def cmd(self, line: str, wait: float = 1.0) -> list[str]:
        if not self.ok:
            return []
        n = len(self.lines)
        self.s.write((line + "\n").encode())
        time.sleep(wait)
        return self.lines[n:]


# ───────────────────────── App (emulator) via adb ─────────────────────────

def adb(*args: str, timeout: float = 30) -> str:
    r = subprocess.run([ADB, *args], capture_output=True, timeout=timeout)
    return r.stdout.decode("utf-8", "replace")


_u2 = None


def _device():
    """uiautomator2 reads the accessibility tree without waiting for UI idle
    (plain `uiautomator dump` fails on screens with live values)."""
    global _u2
    if _u2 is None:
        import uiautomator2 as u2
        _u2 = u2.connect()
    return _u2


def ui() -> list[tuple[str, tuple[int, int]]]:
    """Visible labels (text or content-desc) with their centre coordinates."""
    for _ in range(3):
        try:
            root = ET.fromstring(_device().dump_hierarchy())
        except Exception:
            time.sleep(0.5)
            continue
        items = []
        for node in root.iter("node"):
            label = " ".join((node.get("text") or node.get("content-desc") or "").split())
            m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
            if label and m:
                x1, y1, x2, y2 = map(int, m.groups())
                items.append((label, ((x1 + x2) // 2, (y1 + y2) // 2)))
        if items:
            return items
        time.sleep(0.3)
    return []


def ui_text(items=None) -> str:
    return " | ".join(t for t, _ in (items if items is not None else ui()))


def wait_ui(*needles: str, timeout: float = 15.0, any_of: bool = False) -> tuple[bool, str, float]:
    t0 = time.time()
    txt = ""
    while time.time() - t0 < timeout:
        txt = ui_text()
        low = txt.lower()
        hits = [n.lower() in low for n in needles]
        if (any(hits) if any_of else all(hits)):
            return True, txt, time.time() - t0
        time.sleep(0.3)
    return False, txt, time.time() - t0


def find(needle: str, last: bool = True):
    """Exact label first, then prefix, then substring (avoids 'CONNECT' ⊂ 'disconnects')."""
    items = ui()
    n = needle.lower()
    matches = ([c for t, c in items if t.lower() == n]
               or [c for t, c in items if t.lower().startswith(n)]
               or [c for t, c in items if n in t.lower()])
    if not matches:
        return None
    return matches[-1] if last else matches[0]


def tap(needle: str, last: bool = True) -> bool:
    c = find(needle, last)
    if not c:
        log(f"  tap: '{needle}' not found")
        return False
    adb("shell", "input", "tap", str(c[0]), str(c[1]))
    log(f"  tap '{needle}' at {c}")
    return True


def long_press(needle: str, ms: int = 1800) -> bool:
    c = find(needle)
    if not c:
        log(f"  long-press: '{needle}' not found")
        return False
    adb("shell", "input", "swipe", str(c[0]), str(c[1]), str(c[0]), str(c[1]), str(ms))
    log(f"  long-press '{needle}' {ms} ms at {c}")
    return True


def shot(name: str) -> str:
    path = os.path.join(OUT, f"{name}.png")
    with open(path, "wb") as f:
        f.write(subprocess.run([ADB, "exec-out", "screencap", "-p"], capture_output=True, timeout=30).stdout)
    return os.path.basename(path)


def launch_app() -> None:
    adb("shell", "am", "start", "-W", "-n", f"{PKG}/.MainActivity", timeout=60)


def burst(prefix: str, count: int = 6, interval: float = 0.8) -> list[str]:
    """Rapid screenshots to catch short-lived screens (1-8 s transitions)."""
    names = []
    for k in range(count):
        names.append(shot(f"{prefix}_{k}"))
        time.sleep(interval)
    return names


SHEET_MARKERS = ("READY FOR AUTHENTICATION", "VERIFYING CARD", "ACCESS DENIED", "CAN’T START", "CAN'T START",
                 "Stop charging?", "READY TO CHARGE", "CARD VERIFIED", "PREPARING", "STARTING")


def ensure_dashboard() -> None:
    """Close any sheet/dialog left over by a previous test so failures don't cascade."""
    for _ in range(3):
        txt = ui_text()
        if not any(m.lower() in txt.lower() for m in SHEET_MARKERS):
            return
        if not tap("CANCEL"):
            adb("shell", "input", "keyevent", "4")
            log("  dismissed leftover sheet with BACK")
        time.sleep(1.2)


def app_alive() -> bool:
    return adb("shell", "pidof", PKG).strip() != ""


# ───────────────────────── Result bookkeeping ─────────────────────────

def record(tid: str, name: str, expected: str, actual: str, passed: bool, evidence: list[str] | None = None,
           data: dict | None = None) -> None:
    results.append({"id": tid, "name": name, "expected": expected, "actual": actual,
                    "result": "PASS" if passed else "FAIL", "evidence": evidence or [], "data": data or {}})
    log(f"{'PASS' if passed else 'FAIL'}  {tid} {name}: {actual}")


def run(tid: str, name: str, fn) -> None:
    log(f"── {tid} {name}")
    try:
        fn()
    except Exception as e:
        record(tid, name, "(see test)", f"runner exception: {e}", False)
        traceback.print_exc()


# ───────────────────────── Tests ─────────────────────────

ser: SerialLog


def t1():
    code, h = http("GET", "/api/health")
    ip_lines = ser.cmd("ip", 0.8)
    ip_line = next((l for l in ip_lines if l.startswith("IP ")), "")
    adb("shell", "am", "force-stop", PKG)
    launch_app()
    ok_ui, txt, t = wait_ui("OPEN DASHBOARD", "Connected", timeout=40)
    ev = [shot("T01_welcome_connected")]
    passed = code == 200 and h and h.get("ok") and ok_ui
    record("T1", "ESP32 boots, Wi-Fi up, app connects",
           "Wi-Fi up, IP shown, app shows the wallbox as connected",
           f"health HTTP {code}, fw={h and h.get('fw')}, source={h and h.get('source')}, ip={h and h.get('ip')} "
           f"(AP mode, serial: '{ip_line}'); app welcome connected in {t:.1f}s: "
           f"{'yes' if ok_ui else 'no'} — UI: {txt[:160]}",
           bool(passed), ev, {"health": h})
    tap("OPEN DASHBOARD")
    time.sleep(2.5)


def t2():
    code, t = http("GET", "/api/status")
    ok_fields = (code == 200 and t["device"]["id"] == "WB-001" and t["v"] == 1 and t["type"] == "telemetry"
                 and t["charging"]["state"] in ("IDLE", "COMPLETED") and t["charging"]["contactor"] == "OPEN"
                 and t["power"]["grid"] is True and t["power"]["backup"] is False)
    # Direct protocol check over WebSocket: hello, 2 Hz telemetry, cmd/ack.
    ws = websocket.create_connection(f"ws://{ESP}/ws", timeout=5)
    frames, t0 = [], time.time()
    while time.time() - t0 < 4.0:
        try:
            frames.append(json.loads(ws.recv()))
        except Exception:
            break
    ws.send(json.dumps({"v": 1, "type": "cmd", "id": "e2e-1", "cmd": "GET_STATUS"}))
    ack = None
    t1_ = time.time()
    while time.time() - t1_ < 3:
        f = json.loads(ws.recv())
        if f.get("type") == "ack" and f.get("id") == "e2e-1":
            ack = f
            break
    ws.close()
    kinds = [f.get("type") for f in frames]
    tele = kinds.count("telemetry")
    rate = (tele - 1) / 4.0 if tele > 1 else 0
    ok_ui, txt, _ = wait_ui("WB-001", "Live", timeout=10)
    ev = [shot("T02_dashboard_status")]
    passed = ok_fields and kinds[:1] == ["hello"] and rate >= 1.5 and ack and ack.get("ok") and ok_ui
    record("T2", "App requests status",
           "Correct ESP32 status returned and shown in the app",
           f"/api/status HTTP {code}: {brief(t)}; WS: first frame '{kinds[0] if kinds else None}', "
           f"telemetry {rate:.1f} Hz, GET_STATUS ack ok={ack and ack.get('ok')}; app shows WB-001 + Live: {ok_ui}",
           bool(passed), ev, {"status": t, "wsFrameTypes": kinds})


def t6():
    ok_tap = tap("START CHARGING")
    ok_prompt, _, _ = wait_ui("READY FOR AUTHENTICATION", timeout=10)
    ok_esp, s1, _ = wait_esp(lambda s: s["charging"]["state"] == "AUTH_REQUIRED", 5)
    ev = [shot("T06a_rfid_prompt")]
    code, r = http("POST", "/api/rfid/simulate", {"authorized": True})
    ok_ver, _, tv = wait_ui("CARD VERIFIED", timeout=6)
    ev.append(shot("T06b_card_verified"))
    ok_ready, txt, _ = wait_ui("READY TO CHARGE", timeout=10)
    ev.append(shot("T06c_ready_to_charge"))
    ok_esp2, s2, _ = wait_esp(lambda s: s["charging"]["rfid"] == "AUTHENTICATED" and s["charging"]["state"] == "READY", 5)
    passed = ok_tap and ok_prompt and ok_esp and code == 200 and ok_ver and ok_ready and ok_esp2
    record("T6", "RFID authorized",
           "App shows authenticated state",
           f"app Start → ESP32 entered AUTH_REQUIRED: {ok_esp}; simulated authorized card (HTTP {code}) → "
           f"app 'CARD VERIFIED' after {tv:.1f}s: {ok_ver}; 'READY TO CHARGE' + system check: {ok_ready}; "
           f"ESP32: {brief(s2) if s2 else '?'}",
           bool(passed), ev)


def t3():
    t0 = time.time()
    ok_tap = tap("START CHARGING")
    ok_esp, s, t_esp = wait_esp(lambda s: s["charging"]["state"] == "CHARGING" and s["charging"]["contactor"] == "CLOSED", 8, 0.2)
    ok_ui, txt, _ = wait_ui("CHARGING", "STOP", timeout=10)
    t_ui = time.time() - t0
    time.sleep(1)
    ev = [shot("T03_charging_started")]
    record("T3", "Start charging",
           "ESP32 charging=true, contactor=true; app updates immediately",
           f"ESP32 CHARGING/CLOSED {t_esp:.1f}s after tap: {ok_esp}; app shows CHARGING after {t_ui:.1f}s: {ok_ui}; "
           f"ESP32: {brief(s) if s else '?'}",
           bool(ok_tap and ok_esp and ok_ui), ev)


def t4():
    samples = []
    for _ in range(14):
        t = status()
        samples.append((time.time(), t["measurements"]))
        time.sleep(1.0)
    rows, errs, ok_rng = [], [], True
    for ts, m in samples:
        v, i, p, pf, f = m["voltageV"], m["currentA"], m["powerW"], m["powerFactor"], m["frequencyHz"]
        calc = v * i * pf if None not in (v, i, pf) else None
        err = abs(p - calc) / calc * 100 if calc else None
        if err is not None:
            errs.append(err)
        ok_rng &= (v is not None and 224 <= v <= 237 and f is not None and 49.8 <= f <= 50.2
                   and (pf is None or 0.88 <= pf <= 1.0) and i is not None and 0 <= i <= 25)
        rows.append({"t": round(ts - samples[0][0], 1), **m, "VxIxPF": round(calc, 1) if calc else None,
                     "errPct": round(err, 2) if err is not None else None})
    e0, e1 = samples[0][1]["energyWh"], samples[-1][1]["energyWh"]
    span = samples[-1][0] - samples[0][0]
    p_mean = sum(m["powerW"] for _, m in samples) / len(samples)
    e_expected = p_mean * span / 3600
    e_err = abs((e1 - e0) - e_expected) / e_expected * 100 if e_expected > 0 else 999
    mono = all(samples[k + 1][1]["energyWh"] >= samples[k][1]["energyWh"] for k in range(len(samples) - 1))
    changing = len({round(m["voltageV"], 1) for _, m in samples}) > 3
    ev = [shot("T04_live_measurements")]
    max_err = max(errs) if errs else 999
    passed = ok_rng and max_err < 1.5 and mono and e_err < 12 and changing
    record("T4", "Live measurements",
           "V/I/P/E/f/PF update continuously; P ≈ V×I×PF; energy integrates power",
           f"{len(samples)} samples over {span:.1f}s, values change: {changing}, in range: {ok_rng}; "
           f"max |P − V·I·PF| = {max_err:.2f}%; energy {e0}→{e1} Wh (+{e1 - e0:.1f}) vs ∫P dt ≈ {e_expected:.1f} Wh "
           f"(diff {e_err:.1f}%), monotonic: {mono}; last: V={rows[-1]['voltageV']} I={rows[-1]['currentA']} "
           f"P={rows[-1]['powerW']} f={rows[-1]['frequencyHz']} PF={rows[-1]['powerFactor']}",
           bool(passed), ev, {"samples": rows})


def t5():
    ok_tap = tap("STOP", last=False)
    ok_dlg, _, _ = wait_ui("Stop charging?", timeout=6)
    ev = [shot("T05a_stop_dialog")]
    ok_hold = long_press("Hold to stop charging", 1900)
    ok_esp, s, _ = wait_esp(lambda s: s["charging"]["state"] == "COMPLETED" and s["charging"]["contactor"] == "OPEN", 8)
    time.sleep(1.2)
    s = status()
    m = s["measurements"]
    ok_ui, txt, _ = wait_ui("COMPLETED", timeout=8)
    ev.append(shot("T05b_stopped"))
    zero = (m["currentA"] or 0) < 0.1 and (m["powerW"] or 0) < 5
    record("T5", "Stop charging",
           "charging=false, contactor=false, current→0, power→0",
           f"stop dialog shown: {ok_dlg}; hold-to-confirm sent STOP; ESP32 COMPLETED/OPEN: {ok_esp}; "
           f"I={m['currentA']} A, P={m['powerW']} W; app shows COMPLETED: {ok_ui}",
           bool(ok_tap and ok_dlg and ok_hold and ok_esp and zero and ok_ui), ev)


def t7():
    ensure_dashboard()
    ok_tap = tap("START NEW SESSION") or tap("START CHARGING")
    ok_prompt, _, _ = wait_ui("READY FOR AUTHENTICATION", timeout=10)
    code, _ = http("POST", "/api/rfid/simulate", {"authorized": False})
    ok_denied, txt, _ = wait_ui("ACCESS DENIED", timeout=6)
    ev = [shot("T07_access_denied")]
    ok_esp, s, _ = wait_esp(lambda s: s["charging"]["rfid"] == "DENIED", 4)
    c_rest, r_rest = http("POST", "/api/charging/start")
    ws = websocket.create_connection(f"ws://{ESP}/ws", timeout=5)
    ws.send(json.dumps({"v": 1, "type": "cmd", "id": "e2e-7", "cmd": "START_CHARGING"}))
    ack = None
    t0 = time.time()
    while time.time() - t0 < 4:
        f = json.loads(ws.recv())
        if f.get("type") == "ack" and f.get("id") == "e2e-7":
            ack = f
            break
    ws.close()
    s2 = status()
    blocked = (c_rest == 409 and r_rest and r_rest.get("reason") == "NOT_AUTHORIZED" and ack and not ack["ok"]
               and ack.get("reason") == "NOT_AUTHORIZED" and s2["charging"]["contactor"] == "OPEN")
    tap("CANCEL")
    time.sleep(1.5)
    record("T7", "RFID denied",
           "Charging cannot start",
           f"unknown card → app 'ACCESS DENIED': {ok_denied}; ESP32 rfid=DENIED: {ok_esp}; "
           f"REST start → HTTP {c_rest} {r_rest and r_rest.get('reason')}; protocol START → ok={ack and ack['ok']} "
           f"reason={ack and ack.get('reason')}; contactor stays {s2['charging']['contactor']}",
           bool(ok_tap and ok_prompt and ok_denied and ok_esp and blocked), ev)


def t8():
    ensure_dashboard()
    # Bring the wallbox back to CHARGING first (card at reader + app-equivalent protocol start).
    http("POST", "/api/auth/request")
    http("POST", "/api/rfid/simulate", {"authorized": True})
    wait_esp(lambda s: s["charging"]["state"] == "READY", 6)
    http("POST", "/api/charging/start")
    ok_chg, s0, _ = wait_esp(lambda s: s["charging"]["state"] == "CHARGING" and (s["measurements"]["currentA"] or 0) > 10, 10)
    wait_ui("CHARGING", timeout=6)
    t0 = time.time()
    code, _ = http("POST", "/api/grid/simulate", {"available": False})
    ok_esp, s, t_esp = wait_esp(lambda s: not s["power"]["grid"] and s["power"]["backup"] and s["charging"]["state"] == "GRID_OFF", 6, 0.2)
    ok_ui, txt, t_ui = wait_ui("GRID POWER LOST", "Charging stopped", "Electronics backup active", timeout=10)
    time.sleep(0.8)
    ev = [shot("T08_grid_failure")]
    m = s["measurements"] if s else {}
    no_battery_claim = not re.search(r"battery charging|running on battery|charging from (the )?battery|powered by (the )?battery", txt, re.I)
    _, sess = http("GET", "/api/sessions")
    last = sess["sessions"][0]["status"] if sess and sess.get("sessions") else None
    c_start, r_start = http("POST", "/api/charging/start")
    passed = (ok_chg and ok_esp and s["charging"]["contactor"] == "OPEN" and (m.get("currentA") or 0) == 0
              and ok_ui and no_battery_claim and last == "GRID_LOSS" and r_start and r_start.get("reason") == "GRID_UNAVAILABLE")
    record("T8", "Grid failure",
           "Charging stops, contactor OFF, backup ON; app shows GRID POWER LOST / CHARGING STOPPED / ELECTRONICS BACKUP ACTIVE",
           f"was charging at {s0 and s0['measurements']['currentA']} A; grid cut (HTTP {code}) → ESP32 GRID_OFF in {t_esp:.1f}s: "
           f"{brief(s) if s else '?'}; session closed as {last}; start while off → {r_start and r_start.get('reason')}; "
           f"app banner in {t_ui:.1f}s: {ok_ui}; no 'EV on battery' wording: {no_battery_claim}",
           bool(passed), ev)


def t9():
    ensure_dashboard()
    code, _ = http("POST", "/api/grid/simulate", {"available": True})
    ok_esp, s, t_esp = wait_esp(lambda s: s["power"]["grid"] and not s["power"]["backup"] and s["charging"]["state"] == "IDLE", 8, 0.3)
    ok_ui, txt, _ = wait_ui("GRID POWER RESTORED", "Wallbox ready", timeout=8)
    ev = [shot("T09a_grid_restored")]
    time.sleep(10)
    s2 = status()
    stays_off = s2["charging"]["state"] == "IDLE" and s2["charging"]["contactor"] == "OPEN" and (s2["measurements"]["currentA"] or 0) == 0
    ev.append(shot("T09b_still_not_charging_after_10s"))
    record("T9", "Grid restoration",
           "Grid returns, backup OFF, charging stays OFF until explicitly authorized",
           f"grid restored (HTTP {code}) → ESP32 in {t_esp:.1f}s: {brief(s) if s else '?'}; app 'GRID POWER RESTORED · Wallbox ready': "
           f"{ok_ui}; 10 s later still IDLE/OPEN/0 A: {stays_off}",
           bool(ok_esp and ok_ui and stays_off), ev)


def t10():
    ensure_dashboard()
    lines = ser.cmd("net off 35", 0.8)
    t0 = time.time()
    ok_ui, txt, t_ui = wait_ui("WALLBOX OFFLINE", timeout=40)
    ev = [shot("T10_wallbox_offline")]
    alive = app_alive()
    code, _ = http("GET", "/api/health", timeout=2)
    record("T10", "ESP32 disconnect",
           "App detects communication loss, shows WALLBOX OFFLINE, no crash",
           f"ESP32 API taken offline (serial: {[l for l in lines if 'SUSPENDED' in l][:1]}); API now answers HTTP {code}; "
           f"app shows WALLBOX OFFLINE after {t_ui:.1f}s: {ok_ui}; app process alive: {alive}",
           bool(ok_ui and alive), ev)
    return t0


def t11(t_off: float):
    remaining = max(0, 35 - (time.time() - t_off))
    log(f"  waiting {remaining:.0f}s for the ESP32 API to come back")
    time.sleep(remaining + 1)
    t0 = time.time()
    ok_ui, txt, t_ui = wait_ui("Live", timeout=60)
    ok_ui2, _, _ = wait_ui("READY", timeout=5)
    ev = [shot("T11_reconnected_live")]
    code, h = http("GET", "/api/health")
    record("T11", "ESP32 reconnect",
           "App reconnects automatically; dashboard returns to live data",
           f"API back → app shows Live again after {t_ui:.1f}s: {ok_ui}; state READY visible: {ok_ui2}; "
           f"ESP32 WebSocket clients now: {h and h.get('wsClients')}; app alive: {app_alive()}",
           bool(ok_ui and h and h.get("wsClients", 0) >= 1), ev)


def t12():
    ensure_dashboard()
    code, _ = http("POST", "/api/fault/simulate", {"fault": "VOLTAGE_SENSOR", "active": True})
    ok_esp, s, _ = wait_esp(lambda s: s["charging"]["state"] == "FAULT" and "VOLTAGE_SENSOR" in s["charging"]["faults"], 6)
    ok_ui, txt, _ = wait_ui("VOLTAGE SENSING UNAVAILABLE", timeout=8)
    ev = [shot("T12a_sensor_fault")]
    c_start, r_start = http("POST", "/api/charging/start")
    http("POST", "/api/fault/clear")
    ok_clr, s2, _ = wait_esp(lambda s: s["charging"]["state"] == "IDLE" and not s["charging"]["faults"], 6)
    ev.append(shot("T12b_fault_cleared"))
    record("T12", "Sensor fault (extra)",
           "Voltage-sensor fault blocks charging, value shown as unavailable, clears cleanly",
           f"ESP32 FAULT + VOLTAGE_SENSOR, voltageV={s and s['measurements']['voltageV']}: {ok_esp}; app fault banner: {ok_ui}; "
           f"start → {r_start and r_start.get('reason')}; cleared → IDLE: {ok_clr}",
           bool(ok_esp and ok_ui and r_start and r_start.get("reason") in ("SENSOR_FAULT", "ACTIVE_FAULT") and ok_clr), ev)


def main() -> None:
    global ser
    log(f"results → {os.path.abspath(OUT)}")
    if not re.search(r"^\S+\s+device\s*$", adb("devices"), re.M):
        sys.exit("No emulator/phone visible to adb.")
    apk = os.path.join(os.path.dirname(os.path.abspath(__file__)), "smartcharge-e2e.apk")
    if os.path.exists(apk):  # test build: preset host + readable UI (see firmware/README.md)
        out = adb("install", "-r", apk, timeout=240).strip().splitlines()
        log("installing test APK: " + (out[-1] if out else "?"))
    code, h = http("GET", "/api/health", timeout=2)
    if code == 200 and h and h.get("hw", {}).get("rfid") == "MFRC522":
        log("NOTE: ESP32 runs the real-MFRC522 build; RFID tests need the RFID_SIMULATED build")
    print("\n" + "=" * 70)
    print(" Connect this PC's Wi-Fi to  SmartCharge-WB001  (password: see kApPassword in config.h)")
    print(" The test starts automatically when the ESP32 is reachable.")
    print("=" * 70 + "\n", flush=True)
    t0 = time.time()
    while http("GET", "/api/health", timeout=2)[0] != 200:
        if time.time() - t0 > 900:
            sys.exit("ESP32 not reachable within 15 min — aborting.")
        time.sleep(2)
    log("ESP32 reachable — starting tests")
    adb("shell", "pm", "clear", PKG)  # fresh prefs → build preset: ESP32 @ 192.168.4.1
    adb("logcat", "-c")  # app frame trace (E2E_TRACE build) is collected at the end
    # Known ESP32 starting point: grid on, no faults, no session, no authorization.
    http("POST", "/api/grid/simulate", {"available": True})
    http("POST", "/api/fault/clear")
    http("POST", "/api/sim/load", {"amps": 16})
    http("POST", "/api/charging/stop")
    time.sleep(2)
    try:
        log("ESP32 initial: " + brief(status()))
    except Exception as e:
        log(f"ESP32 status failed: {e}")
    ser = SerialLog()

    run("T1", "ESP32 boots / Wi-Fi / app connects", t1)
    run("T2", "Status", t2)
    run("T6", "RFID authorized", t6)
    run("T3", "Start charging", t3)
    run("T4", "Measurements", t4)
    run("T5", "Stop charging", t5)
    run("T7", "RFID denied", t7)
    run("T8", "Grid failure", t8)
    run("T9", "Grid restoration", t9)
    t_off = {}
    run("T10", "ESP32 disconnect", lambda: t_off.setdefault("t", t10()))
    run("T11", "ESP32 reconnect", lambda: t11(t_off.get("t", time.time())))
    run("T12", "Sensor fault", t12)

    for name, path in (("sessions", "/api/sessions"), ("events", "/api/events"), ("health", "/api/health")):
        with open(os.path.join(OUT, f"esp32_{name}.json"), "w", encoding="utf-8") as f:
            json.dump(http("GET", path)[1], f, indent=2, ensure_ascii=False)

    with open(os.path.join(OUT, "app_logcat.log"), "w", encoding="utf-8") as f:
        f.write(adb("logcat", "-d", "-v", "time", "-s", "flutter:*", timeout=60))

    with open(os.path.join(OUT, "results.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    with open(os.path.join(OUT, "results.md"), "w", encoding="utf-8") as f:
        f.write("| Test | Result | Actual |\n|---|---|---|\n")
        for r in results:
            f.write(f"| {r['id']} {r['name']} | **{r['result']}** | {r['actual'].replace('|', '/')} |\n")
    n_pass = sum(r["result"] == "PASS" for r in results)
    print("\n" + "=" * 70)
    print(f" DONE: {n_pass}/{len(results)} passed.   Results: {os.path.abspath(OUT)}")
    print(" You can now switch this PC's Wi-Fi back to your iPhone hotspot.")
    print("=" * 70, flush=True)


if __name__ == "__main__":
    main()
