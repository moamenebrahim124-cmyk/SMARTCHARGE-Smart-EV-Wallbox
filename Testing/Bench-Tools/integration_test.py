"""FULL END-TO-END INTEGRATION TEST: Flutter app (emulator) <-> Wi-Fi <-> ESP32
(real MFRC522 RFID + real ILI9341 TFT) - SIMULATED measurement and contactor.

Physical steps (prompted in this window): 1x unknown card, 3x Owner card.

Evidence per test: ESP32 REST/WebSocket state, ESP32 serial log (incl. the
firmware-reported TFT screen "[ui] screen X"), app accessibility text and
screenshots. Results: test_results/integration_<timestamp>/ (results.json,
results.md, runner.log, esp32_serial.log, *.png).

SAFETY: no 230 VAC, no contactor coil, no relay GPIO. The firmware is the
HW_SIMULATED build: "contactor" is the simulated ContactorController; no GPIO
is driven. START is only ever sent by the app's own START button (counted).
"""
import json
import os
import re
import sys
import time

import websocket

import e2e_test as e

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
CARD_OK, CARD_BAD = "..E8:06", "..23:07"
results = []
starts_sent = {"n": 0}


def banner(t):
    print("\n" + "#" * 72 + "\n#  " + t.replace("\n", "\n#  ") + "\n" + "#" * 72 + "\n", flush=True)
    try:
        import winsound
        winsound.Beep(880, 300)
    except Exception:
        pass


def rec(tid, name, action, expected, actual, ok, evidence=(), limitation=""):
    results.append({"id": tid, "name": name, "action": action, "expected": expected, "actual": actual,
                    "result": "PASS" if ok is True else ("FAIL" if ok is False else ok),
                    "evidence": list(evidence), "limitation": limitation})
    e.log(f"{'PASS' if ok is True else ('FAIL' if ok is False else ok)}  {tid} {name}: {actual}")


# ── ESP32 helpers ──
def st():
    try:
        return e.status()
    except Exception:
        return None


def ch(s):
    return (s or {}).get("charging", {})


def relay(s):
    return ch(s).get("contactor")


def serial_lines(since):
    return e.ser.lines[since:]


def mark():
    return len(e.ser.lines)


def wait_serial(pattern, since, timeout):
    rx = re.compile(pattern)
    end = time.time() + timeout
    while time.time() < end:
        for l in e.ser.lines[since:]:
            if rx.search(l):
                return l
        time.sleep(0.1)
    return None


def screens(since):
    return [l.split("screen ", 1)[1].strip() for l in e.ser.lines[since:] if l.startswith("[ui] screen ")]


def reset_esp32():
    e.ser.s.rts = True
    time.sleep(0.15)
    e.ser.s.rts = False


def first_status_after_boot(timeout=90):  # PC/emulator Wi-Fi rejoin after an AP restart
    t0 = time.time()
    while time.time() - t0 < timeout:
        s = st()
        if s:
            return s, time.time() - t0
        time.sleep(0.3)
    return None, timeout


# ── App helpers ──
def app_text():
    try:
        return e.ui_text()
    except Exception as ex:
        return f"(ui read failed: {ex})"


def wait_tap(label, timeout=10, last=True):
    """Poll the app UI until [label] is visible (e.g. after a reconnect), then tap it."""
    end = time.time() + timeout
    while time.time() < end:
        if e.find(label, last):
            return e.tap(label, last)
        time.sleep(0.5)
    return False


def app_start():
    """Dashboard START opens the sheet; START is sent only by the explicit press
    on 'READY TO CHARGE' (the app never starts by itself)."""
    t0 = time.time()
    while time.time() - t0 < 30:
        s = st()
        if ch(s).get("state") == "CHARGING":
            return True, s
        if e.find("READY TO CHARGE"):
            if wait_tap("START CHARGING", 5):
                starts_sent["n"] += 1
            time.sleep(2)
        else:
            wait_tap("START CHARGING", 10)
            e.wait_ui("READY TO CHARGE", timeout=10)
    return ch(st()).get("state") == "CHARGING", st()


def app_stop():
    ok_btn = wait_tap("STOP", 10, last=False)
    ok_dlg, _, _ = e.wait_ui("Stop charging?", timeout=10)
    ok_hold = e.long_press("Hold to stop charging", 1900)
    return ok_btn and ok_dlg and ok_hold


def ws_start_attempt(tag):
    """Direct protocol START (what any client could send) -> must be rejected unless READY."""
    try:
        ws = websocket.create_connection(f"ws://{e.ESP}/ws", timeout=5)
        tag = f"{tag}-{time.time_ns():x}"  # unique: the wallbox rejects replayed command IDs
        ws.send(json.dumps({"v": 1, "type": "cmd", "id": tag, "cmd": "START_CHARGING"}))
        t0 = time.time()
        while time.time() - t0 < 4:
            f = json.loads(ws.recv())
            if f.get("type") == "ack" and f.get("id") == tag:
                ws.close()
                return f
        ws.close()
    except Exception as ex:
        return {"ok": None, "reason": f"ws error {ex}"}
    return {"ok": None, "reason": "no ack"}


def wait_card(prompt, pattern, since, timeout=600):
    banner(prompt)
    return wait_serial(pattern, since, timeout)


# ───────────────────────────── main ─────────────────────────────
def main():
    e.log(f"results -> {os.path.abspath(e.OUT)}")
    e.ser = e.SerialLog()

    # ── B. ESP32 startup (serial only, before Wi-Fi) ──
    m = mark()
    reset_esp32()
    boot = wait_serial(r"\[api\] ready", m, 25)
    prompt = wait_serial(r"\[ui\] screen SCAN_PROMPT", m, 25)
    lines = serial_lines(m)
    disp = next((l for l in lines if "[ui] display ready" in l), None)
    regs = next((l for l in lines if "[ui] panel regs" in l), None)
    rfid = next((l for l in lines if "self-check OK" in l), None)
    hw = next((l for l in lines if "CONTACTOR/RELAY" in l), "")
    tele = e.ser.cmd("status", 1.5)
    tj = next((json.loads(l) for l in tele if l.startswith("{") and '"charging"' in l), None)
    rec("B1", "ESP32 boot", "Reset ESP32 (RTS), read serial", "normal boot, API up",
        f"boot complete: {bool(boot)}; {hw.strip()}", bool(boot), ["esp32_serial.log"])
    rec("B2", "TFT init", "boot", "display ready, panel registers verified",
        f"{disp}; {regs}", bool(disp and regs and "009C" in regs), ["esp32_serial.log"])
    rec("B3", "RFID init", "boot", "MFRC522 self-check OK", rfid or "no self-check line", bool(rfid), ["esp32_serial.log"])
    rec("B4", "Relay OFF at boot", "first telemetry after boot", "contactor OPEN (relay OFF)",
        f"state={ch(tj).get('state')} rfid={ch(tj).get('rfid')} contactor={relay(tj)}",
        bool(tj) and relay(tj) == "OPEN" and ch(tj).get("state") in ("IDLE", "AUTH_REQUIRED"),
        ["esp32_serial.log"], "SIMULATED contactor: no relay GPIO is configured (pins::kRelay = -1)")
    rec("C1", "TFT boot screen", "boot", "'SMART EV WALLBOX' / 'Please scan RFID'",
        f"firmware-reported screens: {screens(m)}", bool(prompt), ["esp32_serial.log"],
        "screen identity from firmware log; physical appearance needs visual confirmation")

    # ── Wi-Fi ──
    if e.http("GET", "/api/health", timeout=2)[0] != 200:
        banner("ACTION 1/5:  connect this PC's Wi-Fi to  SmartCharge-WB001  (password: see kApPassword in config.h)\n"
               "The test continues automatically when the ESP32 is reachable.")
        t0 = time.time()
        while e.http("GET", "/api/health", timeout=2)[0] != 200:
            if time.time() - t0 > 900:
                sys.exit("ESP32 not reachable within 15 min")
            time.sleep(2)
    code, h = e.http("GET", "/api/health")
    e.log(f"ESP32 health: {json.dumps(h)[:300]}")

    # ── A. Application startup ──
    out = e.adb("install", "-r", os.path.join(os.path.dirname(os.path.abspath(__file__)), "smartcharge-e2e.apk"),
                timeout=240).strip().splitlines()
    e.adb("shell", "pm", "clear", e.PKG)
    e.adb("logcat", "-c")
    e.launch_app()
    ok_w, txt_w, t_w = e.wait_ui("OPEN DASHBOARD", "Connected", timeout=45)
    ev = [e.shot("A1_welcome_connected")]
    e.tap("OPEN DASHBOARD")
    ok_d, txt_d, _ = e.wait_ui("Live", "WB-001", timeout=20)
    ev.append(e.shot("A2_dashboard"))
    rec("A1", "App startup + ESP32 link", "install test APK, launch app (emulator), open dashboard",
        "app connects to the ESP32, dashboard Live",
        f"APK install: {out[-1] if out else '?'}; health HTTP {code} fw={h and h.get('fw')}; "
        f"welcome connected in {t_w:.1f}s: {ok_w}; dashboard Live/WB-001: {ok_d}",
        bool(ok_w and ok_d), ev,
        "No separate backend exists: the app talks to the ESP32 directly. Protocol v1 over "
        f"WebSocket ws://{e.ESP}/ws (hello/telemetry 2 Hz/cmd+ack/event/rfid) + REST http://{e.ESP}/api/*")

    # ── G. Start before authentication ──
    c_rest, r_rest = e.http("POST", "/api/charging/start")
    ack = ws_start_attempt("it-pre-auth")
    s = st()
    rec("G1", "Start before authentication is rejected", "REST POST /api/charging/start + WS START_CHARGING while IDLE",
        "rejected NOT_AUTHORIZED, relay stays OFF",
        f"REST HTTP {c_rest} {r_rest and r_rest.get('reason')}; WS ack ok={ack.get('ok')} reason={ack.get('reason')}; "
        f"contactor={relay(s)} state={ch(s).get('state')}",
        c_rest == 409 and ack.get("ok") is False and relay(s) == "OPEN", [])

    # ── C/G. Grid unavailable screen + interlock (simulated grid) ──
    m = mark()
    e.http("POST", "/api/grid/simulate", {"available": False})
    g = wait_serial(r"\[ui\] screen NO_GRID", m, 8)
    c_g, r_g = e.http("POST", "/api/charging/start")
    ok_ui_g, txt_g, _ = e.wait_ui("GRID POWER LOST", timeout=10)
    evg = [e.shot("C9_grid_unavailable_app")]
    e.http("POST", "/api/grid/simulate", {"available": True})
    g2 = wait_serial(r"\[ui\] screen SCAN_PROMPT", m, 10)
    s = st()
    rec("C9", "TFT 'Grid unavailable' + start blocked", "simulated grid loss, start attempt, grid restore",
        "TFT NO_GRID, start rejected, relay OFF, back to prompt",
        f"screens {screens(m)}; start -> HTTP {c_g} {r_g and r_g.get('reason')}; app banner: {ok_ui_g}; "
        f"after restore contactor={relay(s)} state={ch(s).get('state')}",
        bool(g and g2) and c_g == 409 and relay(s) == "OPEN", evg, "grid is SIMULATED (no mains sensing hardware)")
    e.ensure_dashboard()
    time.sleep(3)

    # ── I5-9 / D2. Unknown card ──
    m = mark()
    hit = wait_card(f"ACTION 2/5:  TAP THE UNKNOWN (NOT ENROLLED) CARD {CARD_BAD} on the reader, then REMOVE it.",
                    r"\[ui\] screen ACCESS_DENIED", m)
    s_den = st()
    ok_app_den, txt_den, _ = e.wait_ui("DENIED", timeout=5)
    evd = [e.shot("I06_access_denied_app")]
    ack_d = ws_start_attempt("it-after-deny")
    c_d, r_d = e.http("POST", "/api/charging/start")
    removed = wait_serial(r"\[rfid\] card removed", m, 60)
    back = wait_serial(r"\[ui\] screen SCAN_PROMPT", m + 1, 15)
    s_back = st()
    sc = screens(m)
    rec("I5-9", "Unknown card -> Access Denied -> relay OFF -> back to prompt",
        f"physical tap of {CARD_BAD} on the MFRC522, then remove",
        "TFT CHECKING -> ACCESS_DENIED -> SCAN_PROMPT; ESP32 rfid=DENIED; START rejected; relay OFF",
        f"TFT screens {sc}; ESP32 at denial: state={ch(s_den).get('state')} rfid={ch(s_den).get('rfid')} "
        f"contactor={relay(s_den)}; WS START -> ok={ack_d.get('ok')} {ack_d.get('reason')}; REST start -> HTTP {c_d} "
        f"{r_d and r_d.get('reason')}; card removed: {bool(removed)}; app shows DENIED: {ok_app_den}; "
        f"after: state={ch(s_back).get('state')} contactor={relay(s_back)}",
        bool(hit and "ACCESS_DENIED" in sc and sc[-1] == "SCAN_PROMPT" and ack_d.get("ok") is False
             and relay(s_den) == "OPEN" and relay(s_back) == "OPEN"),
        evd + ["esp32_serial.log"])
    e.ensure_dashboard()

    # ── I10-24. Owner card -> READY -> app START -> CHARGING -> comm loss -> app STOP ──
    m = mark()
    hit = wait_card(f"ACTION 3/5:  TAP THE OWNER CARD {CARD_OK} on the reader, then REMOVE it.\n"
                    "Then watch: app START and STOP are pressed automatically.", r"\[ui\] screen ACCESS_GRANTED", m)
    s_rdy = st()
    sc = screens(m)
    ok_app_rdy, txt_rdy, _ = e.wait_ui("READY", timeout=10)
    evr = [e.shot("I15_app_ready")]
    rec("I10-15", "Owner card -> Checking -> Access Granted / Charging Ready / Welcome, Owner; app READY",
        f"physical tap of {CARD_OK}", "TFT CHECKING -> ACCESS_GRANTED (user Owner); ESP32 READY/AUTHENTICATED; app sees READY",
        f"TFT screens {sc}; ESP32 state={ch(s_rdy).get('state')} rfid={ch(s_rdy).get('rfid')} contactor={relay(s_rdy)}; "
        f"app READY visible: {ok_app_rdy} ({txt_rdy[:140]})",
        bool(hit and "CHECKING" in sc and ch(s_rdy).get("state") == "READY" and ok_app_rdy), evr + ["esp32_serial.log"],
        "TFT text identity from firmware log; 'Welcome, Owner' drawn from the authorized user name")
    # I16: relay stays OFF while READY, nothing sends START by itself.
    m16 = mark()
    samples = []
    for _ in range(8):
        samples.append(relay(st()))
        time.sleep(0.6)
    auto = [l for l in serial_lines(m16) if "cmd START_CHARGING" in l]
    rec("I16", "Relay OFF while READY until app START", "observe 5 s in READY, no START pressed",
        "contactor OPEN in every sample, no START command", f"samples {samples}; START commands seen: {len(auto)}",
        all(x == "OPEN" for x in samples) and not auto, [])
    # G: TFT failure while READY does not change state / start charging.
    m_t = mark()
    e.ser.cmd("tft glitch", 0.3)
    recov = wait_serial(r"\[ui\] display recovered", m_t, 15)
    s_t = st()
    rec("G7", "TFT failure does not activate charging", "panel SWRESET (emulated TFT glitch) while READY",
        "display recovered, state still READY, relay OFF",
        f"{recov}; state={ch(s_t).get('state')} contactor={relay(s_t)}",
        bool(recov) and ch(s_t).get("state") == "READY" and relay(s_t) == "OPEN", ["esp32_serial.log"])
    # I17-19: app START.
    m17 = mark()
    ok_start, s_chg = app_start()
    ok_app_chg, txt_chg, _ = e.wait_ui("CHARGING", timeout=10)
    evc = [e.shot("I19_app_charging")]
    tft_chg = wait_serial(r"\[ui\] screen STATUS", m17, 5)
    cmds = [l for l in serial_lines(m17) if "[ws] cmd" in l]
    rec("I17-19 / F4-6", "App START -> relay ON -> app CHARGING",
        "press the app's START CHARGING button (authenticated READY state)",
        "ESP32 CHARGING, contactor CLOSED, app shows CHARGING",
        f"ESP32 state={ch(s_chg).get('state')} contactor={relay(s_chg)}; commands: {cmds}; app CHARGING: {ok_app_chg}; "
        f"P={s_chg and s_chg['measurements'].get('powerW')} W (SIMULATED); TFT: {tft_chg}",
        bool(ok_start and relay(s_chg) == "CLOSED" and ok_app_chg), evc,
        "relay = SIMULATED contactor (commanded state); no GPIO, no coil, no mains. Active-LOW/HIGH not determinable.")
    # J: communication loss while charging.
    m_j = mark()
    e.ser.cmd("net off 25", 0.5)
    ok_off, txt_off, t_off = e.wait_ui("WALLBOX OFFLINE", timeout=40)
    evj = [e.shot("J1_app_offline")]
    # ESP32 view during the outage (serial only - the API is down).
    tele = e.ser.cmd("status", 1.2)
    tj = next((json.loads(l) for l in tele if l.startswith("{") and '"charging"' in l), None)
    e.log(f"  during outage: {ch(tj)}")
    ok_back, _, t_back = e.wait_ui("Live", timeout=90)
    time.sleep(3)
    s_after = st()
    cmds_j = [l for l in serial_lines(m_j) if "cmd START_CHARGING" in l]
    rec("J1", "Comm loss: app reports connection loss", "suspend ESP32 API/WebSocket for 25 s (serial `net off 25`)",
        "app shows WALLBOX OFFLINE, recovers to Live", f"OFFLINE after {t_off:.1f}s: {ok_off}; Live again: {ok_back}",
        bool(ok_off and ok_back), evj)
    rec("J2", "Comm loss: charging continues under local control", "same outage, ESP32 state read over serial",
        "charging continues (policy: LOCAL SAFETY > NETWORK > CLOUD); local card-tap stop: integration_rerun.py J2b/J2c",
        f"during outage: state={ch(tj).get('state')} contactor={relay(tj)}",
        ch(tj).get("state") == "CHARGING" and relay(tj) == "CLOSED", ["esp32_serial.log"])
    rec("J3", "No automatic START after reconnection", "reconnect app", "no START_CHARGING generated",
        f"START commands during outage+reconnect: {len(cmds_j)}; state after: {ch(s_after).get('state')}",
        not cmds_j, ["esp32_serial.log"])
    # I21-23: app STOP.
    m21 = mark()
    e.ensure_dashboard()
    ok_stop = app_stop()
    ok_e, s_stop, _ = e.wait_esp(lambda s: relay(s) == "OPEN" and ch(s).get("state") in ("COMPLETED", "IDLE"), 10)
    ok_app_stop, txt_stop, _ = e.wait_ui("COMPLETED", timeout=8)
    evs = [e.shot("I23_app_completed")]
    tft_stop = wait_serial(r"\[ui\] screen SCAN_PROMPT", m21, 6)
    rec("I21-23 / F7-8", "App STOP -> relay OFF -> app idle", "app STOP + hold-to-confirm",
        "contactor OPEN, state IDLE/AUTH_REQUIRED, app updates",
        f"ESP32 state={ch(s_stop).get('state')} contactor={relay(s_stop)} I={s_stop and s_stop['measurements'].get('currentA')} A; "
        f"app COMPLETED: {ok_app_stop}; TFT back to prompt: {bool(tft_stop)}",
        bool(ok_stop and ok_e and ok_app_stop), evs,
        "ESP32 ends a stopped session in COMPLETED (idle, accepts a new card) - not literally IDLE")
    # I25-27 / F9: reboot.
    m25 = mark()
    reset_esp32()
    s_boot, t_boot = first_status_after_boot()
    p25 = wait_serial(r"\[ui\] screen SCAN_PROMPT", m25, 25)
    rec("I25-27 / F9", "Reboot -> relay OFF, TFT prompt", "ESP32 reset (RTS)",
        "first telemetry after boot: contactor OPEN, IDLE; TFT Please scan RFID",
        f"first status {t_boot:.1f}s after reset: state={ch(s_boot).get('state')} contactor={relay(s_boot)}; TFT: {bool(p25)}",
        relay(s_boot) == "OPEN" and bool(p25), ["esp32_serial.log"])
    e.wait_ui("Live", timeout=60)
    e.ensure_dashboard()

    # ── D5. Authorization timeout ──
    m = mark()
    hit = wait_card(f"ACTION 4/5:  TAP THE OWNER CARD {CARD_OK} again, then REMOVE it.\n"
                    "Then wait ~90 s (authorization timeout test - nothing to do).", r"\[ui\] screen ACCESS_GRANTED", m)
    t0 = time.time()
    exp = wait_serial(r"Authorization expired", m, 120)
    t_exp = time.time() - t0
    back = wait_serial(r"\[ui\] screen SCAN_PROMPT", m, 5)
    s5 = st()
    rec("D5", "Authorization timeout", "Owner card, no START for 90 s",
        "authorization expires -> IDLE, TFT Please scan RFID, relay OFF",
        f"granted: {bool(hit)}; expired after {t_exp:.0f}s: {bool(exp)}; TFT prompt: {bool(back)}; "
        f"state={ch(s5).get('state')} contactor={relay(s5)}",
        bool(hit and exp and back) and relay(s5) == "OPEN", ["esp32_serial.log"])

    # ── G. ESP32 reset while charging ──
    e.ensure_dashboard()
    m = mark()
    hit = wait_card(f"ACTION 5/5:  TAP THE OWNER CARD {CARD_OK} once more, then REMOVE it.\n"
                    "The test starts charging from the app, then resets the ESP32.", r"\[ui\] screen ACCESS_GRANTED", m)
    e.wait_ui("READY", timeout=10)
    ok_start, s_c = app_start()
    m_r = mark()
    reset_esp32()
    s_boot, t_boot = first_status_after_boot()
    time.sleep(1)
    ok_l, _, _ = e.wait_ui("Live", timeout=60)
    time.sleep(5)
    s_l = st()
    cmds_r = [l for l in serial_lines(m_r) if "cmd START_CHARGING" in l]
    evx = [e.shot("G6_after_reset_while_charging")]
    rec("G6", "ESP32 reset while charging -> safe state, no auto restart", "app START, then ESP32 reset (RTS)",
        "after reboot contactor OPEN, IDLE; app reconnects; no START generated",
        f"before reset: state={ch(s_c).get('state')} contactor={relay(s_c)}; first status after boot ({t_boot:.1f}s): "
        f"state={ch(s_boot).get('state')} contactor={relay(s_boot)}; app Live: {ok_l}; 5 s later state={ch(s_l).get('state')} "
        f"contactor={relay(s_l)}; START after reset: {len(cmds_r)}",
        bool(ok_start and relay(s_c) == "CLOSED" and relay(s_boot) == "OPEN" and relay(s_l) == "OPEN" and not cmds_r), evx)

    # ── Global: no unexpected START ──
    all_starts = [l for l in e.ser.lines if "cmd START_CHARGING" in l]
    rec("G10", "No unexpected START command", "count START_CHARGING commands in the ESP32 log",
        "only the app START presses and the 2 deliberate rejected probes",
        f"{len(all_starts)} START_CHARGING commands logged; app START taps: {starts_sent['n']}; deliberate WS probes: 2",
        len(all_starts) <= starts_sent["n"] + 2, ["esp32_serial.log"])

    # ── Save ──
    with open(os.path.join(e.OUT, "app_logcat.log"), "w", encoding="utf-8") as f:
        f.write(e.adb("logcat", "-d", "-v", "time", "-s", "flutter:*", timeout=60))
    with open(os.path.join(e.OUT, "results.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    with open(os.path.join(e.OUT, "results.md"), "w", encoding="utf-8") as f:
        f.write("| ID | Test | Result | Actual | Limitation |\n|---|---|---|---|---|\n")
        for r in results:
            f.write(f"| {r['id']} | {r['name']} | **{r['result']}** | {r['actual'].replace('|', '/')} | {r['limitation']} |\n")
    n = sum(r["result"] == "PASS" for r in results)
    banner(f"DONE: {n}/{len(results)} passed.  Results: {os.path.abspath(e.OUT)}\n"
           "Switch this PC's Wi-Fi back to your usual network. You can close this window.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        traceback.print_exc()
        e.log("RUNNER EXCEPTION - see console")
    finally:
        # Cancel whatever this run left open, then free COM7.
        try:
            e.ensure_dashboard()
            e.http("POST", "/api/v1/cmd", {"v": 1, "type": "cmd", "id": f"it-end-{time.time_ns():x}", "cmd": "CANCEL_AUTHORIZATION"})
            e.http("POST", "/api/charging/stop")
            e.ser.s.close()
        except Exception:
            pass
    input("\nPress Enter to close...")
