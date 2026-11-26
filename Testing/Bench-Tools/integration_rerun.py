"""Targeted integration re-run: I21-23, I25-27, G6, updated J2 (+ G11 stale/duplicate START).

App (emulator) <-> Wi-Fi <-> ESP32 (real MFRC522 + TFT); measurement and contactor SIMULATED.
Physical steps (prompted in this window): 6 card taps.

Fixes vs. integration_test.py:
* buttons are polled up to 10 s (not tapped once 0.2 s after a reconnect);
* up to 90 s are allowed for the PC/emulator to rejoin the ESP32 Wi-Fi after a reboot;
* every app flow / wallbox authorization started here is cancelled at the end;
* COM7 is closed before the window waits for Enter.
"""
import json
import os
import sys
import time
import uuid

import websocket

import e2e_test as e
import integration_test as it
from integration_test import ch, mark, rec, relay, reset_esp32, results, screens, serial_lines, st, wait_serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
CARD_OK, CARD_BAD = "..E8:06", "..23:07"
REJOIN_S = 90
starts_pressed = {"n": 0}


# ── helpers ──
def boot_telemetry(since, timeout=45):
    """First telemetry the ESP32 prints after a reset (setup can block ~20 s on a Wi-Fi join,
    so a 'status' command sent right after boot gets no reply). Requires the relay-OFF init line too."""
    end = time.time() + timeout
    while time.time() < end:
        lines = serial_lines(since)
        init_off = any("[relay] init" in l and "relay OFF" in l for l in lines)
        for l in lines:
            i = l.find('{"v":1,"type":"telemetry"')
            if i >= 0 and init_off:
                try:
                    return json.loads(l[i:])
                except ValueError:
                    pass
        time.sleep(0.5)
    return None


def wait_tap(label, timeout=10, last=True):
    """Poll the app UI until [label] is visible, then tap it."""
    end = time.time() + timeout
    while time.time() < end:
        if e.find(label, last):
            return e.tap(label, last)
        time.sleep(0.5)
    e.log(f"  '{label}' not visible within {timeout}s")
    return False


def app_start():
    """Dashboard START → sheet 'READY TO CHARGE' → explicit START press."""
    t0 = time.time()
    while time.time() - t0 < 30:
        s = st()
        if ch(s).get("state") == "CHARGING":
            return True, s
        if e.find("READY TO CHARGE"):
            if wait_tap("START CHARGING", 5):
                starts_pressed["n"] += 1
            time.sleep(2)
        else:
            wait_tap("START CHARGING", 10)
            e.wait_ui("READY TO CHARGE", timeout=10)
    s = st()
    return ch(s).get("state") == "CHARGING", s


def app_stop():
    ok_btn = wait_tap("STOP", 10, last=False)
    ok_dlg, _, _ = e.wait_ui("Stop charging?", timeout=10)
    ok_hold = False
    end = time.time() + 5
    while time.time() < end and not ok_hold:
        ok_hold = e.long_press("Hold to stop charging", 1900)
        if not ok_hold:
            time.sleep(0.5)
    return ok_btn and ok_dlg and ok_hold


def wait_live(timeout=REJOIN_S):
    return e.wait_ui("Live", timeout=timeout)


def ws_cmd(cmd, args=None, cid=None):
    cid = cid or f"rr-{uuid.uuid4().hex[:12]}"
    try:
        ws = websocket.create_connection(f"ws://{e.ESP}/ws", timeout=5)
        ws.send(json.dumps({"v": 1, "type": "cmd", "id": cid, "cmd": cmd, **({"args": args} if args else {})}))
        t0 = time.time()
        while time.time() - t0 < 4:
            f = json.loads(ws.recv())
            if f.get("type") == "ack" and f.get("id") == cid:
                ws.close()
                return f
        ws.close()
    except Exception as ex:
        return {"ok": None, "reason": f"ws error {ex}"}
    return {"ok": None, "reason": "no ack"}


def card(prompt, pattern, since, timeout=600):
    it.banner(prompt)
    return wait_serial(pattern, since, timeout)


def cleanup():
    """Cancel every flow this run may have left open; prove the relay is OFF."""
    e.log("── cleanup")
    for _ in range(3):
        if not e.tap("CANCEL"):
            break
        time.sleep(1)
    e.ensure_dashboard()
    ws_cmd("CANCEL_AUTHORIZATION")
    e.http("POST", "/api/charging/stop")
    s = st()
    if s is None:
        e.log("  ESP32 unreachable over Wi-Fi - resetting it (contactor opens at boot)")
        reset_esp32()
        time.sleep(4)
        tele = e.ser.cmd("status", 1.5)
        s = next((json.loads(l) for l in tele if l.startswith("{") and '"charging"' in l), None)
    rec("CLEANUP", "All flows cancelled at the end", "close sheets, CANCEL_AUTHORIZATION, STOP",
        "ESP32 not charging, contactor OPEN, no authorization pending",
        f"state={ch(s).get('state')} contactor={relay(s)} authId={ch(s).get('authId')}",
        relay(s) == "OPEN" and ch(s).get("state") != "CHARGING" and not ch(s).get("authId"), [])


# ── main ──
def main():
    e.log(f"results -> {os.path.abspath(e.OUT)}")
    e.ser = e.SerialLog()
    if e.http("GET", "/api/health", timeout=2)[0] != 200:
        it.banner("Connect this PC's Wi-Fi to  SmartCharge-WB001  (password: see kApPassword in config.h)\n"
                  "(turn OFF 'Connect automatically' for your other networks first)")
        while e.http("GET", "/api/health", timeout=2)[0] != 200:
            time.sleep(2)
    out = e.adb("install", "-r", os.path.join(os.path.dirname(os.path.abspath(__file__)), "smartcharge-e2e.apk"),
                timeout=240).strip().splitlines()
    e.log("APK: " + (out[-1] if out else "?"))
    e.adb("shell", "pm", "clear", e.PKG)
    e.launch_app()
    e.wait_ui("OPEN DASHBOARD", "Connected", timeout=45)
    wait_tap("OPEN DASHBOARD", 10)
    ok_d, _, _ = e.wait_ui("Live", "WB-001", timeout=20)
    e.log(f"app dashboard live: {ok_d}")

    # ── A: J2 (charging continues on disconnect) + local card-tap stop ──
    m = mark()
    card(f"STEP 1/6: TAP THE OWNER CARD {CARD_OK}, then REMOVE it (charging will start from the app).",
         r"\[ui\] screen ACCESS_GRANTED", m)
    ok_start, s_c = app_start()
    e.log(f"  charging started: {ok_start} {ch(s_c)}")
    m_j = mark()
    e.ser.cmd("net off 25", 0.5)
    ok_off, _, t_off = e.wait_ui("WALLBOX OFFLINE", timeout=40)
    evj = [e.shot("J1_app_offline")]
    tele = e.ser.cmd("status", 1.2)
    tj = next((json.loads(l) for l in tele if l.startswith("{") and '"charging"' in l), None)
    ok_back, _, _ = wait_live()
    time.sleep(2)
    s_after = st()
    starts_j = [l for l in serial_lines(m_j) if "cmd START_CHARGING -> ok" in l]
    rec("J2a", "App disconnect: charging continues (policy: local safety > network)",
        "app START, then suspend the ESP32 API for 25 s",
        "app shows WALLBOX OFFLINE; ESP32 keeps CHARGING/CLOSED; app reconnects; no new START",
        f"charging before: {ok_start}; app OFFLINE after {t_off:.1f}s: {ok_off}; during outage: state={ch(tj).get('state')} "
        f"contactor={relay(tj)}; app Live again: {ok_back}; after: state={ch(s_after).get('state')}; new STARTs: {len(starts_j)}",
        bool(ok_start and ok_off and ok_back and ch(tj).get("state") == "CHARGING" and relay(tj) == "CLOSED"
             and not starts_j), evj + ["esp32_serial.log"], "contactor SIMULATED")

    m = mark()
    hit = card(f"STEP 2/6: while it is charging, TAP THE UNKNOWN CARD {CARD_BAD}, then REMOVE it (must NOT stop).",
               r"ignored: the session belongs to another card", m)
    time.sleep(1)
    s2 = st()
    rec("J2b", "Different card during CHARGING is ignored", f"tap {CARD_BAD} while charging",
        "logged as ignored; still CHARGING, contactor CLOSED",
        f"log: {hit}; state={ch(s2).get('state')} contactor={relay(s2)}",
        bool(hit) and ch(s2).get("state") == "CHARGING" and relay(s2) == "CLOSED", ["esp32_serial.log"])

    m = mark()
    hit = card(f"STEP 3/6: TAP THE OWNER CARD {CARD_OK} again, then REMOVE it (must STOP charging).",
               r"Charging stopped by card", m)
    ok_e, s3, _ = e.wait_esp(lambda s: relay(s) == "OPEN" and ch(s).get("state") == "COMPLETED", 8)
    ok_app, _, _ = e.wait_ui("COMPLETED", timeout=10)
    evs = [e.shot("J2c_card_stop_app")]
    rec("J2c", "Local stop without the app: same card during CHARGING stops the session",
        f"tap {CARD_OK} while charging", "session ends, contactor OPEN, app shows COMPLETED",
        f"log: {hit}; ESP32 state={ch(s3).get('state')} contactor={relay(s3)}; app COMPLETED: {ok_app}",
        bool(hit and ok_e and ok_app), evs + ["esp32_serial.log"], "relay = SIMULATED contactor")

    # ── B: I21-23 app STOP, I25-27 reboot ──
    e.ensure_dashboard()
    m = mark()
    card(f"STEP 4/6: TAP THE OWNER CARD {CARD_OK}, then REMOVE it (app START, app STOP, then a reboot).",
         r"\[ui\] screen ACCESS_GRANTED", m)
    ok_start, s_c = app_start()
    m21 = mark()
    ok_stop = app_stop()
    ok_e, s_stop, _ = e.wait_esp(lambda s: relay(s) == "OPEN" and ch(s).get("state") in ("COMPLETED", "IDLE"), 10)
    ok_app_stop, _, _ = e.wait_ui("COMPLETED", timeout=10)
    evs = [e.shot("I23_app_completed")]
    tft_stop = wait_serial(r"\[ui\] screen SCAN_PROMPT", m21, 8)
    stops = [l for l in serial_lines(m21) if "cmd STOP_CHARGING -> ok" in l]
    rec("I21-23 / F7-8", "App STOP -> relay OFF -> app idle", "app STOP + hold-to-confirm",
        "STOP_CHARGING accepted, contactor OPEN, app COMPLETED, TFT prompt",
        f"charging before: {ok_start} ({ch(s_c).get('state')}/{relay(s_c)}); stop gesture: {ok_stop}; STOP acks: {len(stops)}; "
        f"ESP32 state={ch(s_stop).get('state')} contactor={relay(s_stop)}; app COMPLETED: {ok_app_stop}; TFT prompt: {bool(tft_stop)}",
        bool(ok_start and ok_stop and stops and ok_e and ok_app_stop), evs + ["esp32_serial.log"])

    m25 = mark()
    reset_esp32()
    t0 = time.time()
    boot_line = wait_serial(r"Wallbox started", m25, 20)
    ts = boot_telemetry(m25)
    p25 = wait_serial(r"\[ui\] screen SCAN_PROMPT", m25, 20)
    s_boot, t_boot = it.first_status_after_boot(REJOIN_S)
    ok_l, _, _ = wait_live()
    rec("I25-27 / F9", "Reboot -> relay OFF, TFT prompt, app reconnects", "ESP32 reset (RTS)",
        "right after boot (serial) contactor OPEN/IDLE; TFT prompt; Wi-Fi status OPEN; app Live",
        f"boot: {bool(boot_line)}; serial status: state={ch(ts).get('state')} contactor={relay(ts)}; TFT: {bool(p25)}; "
        f"Wi-Fi status after {t_boot:.0f}s: state={ch(s_boot).get('state')} contactor={relay(s_boot)}; app Live: {ok_l}",
        bool(boot_line and relay(ts) == "OPEN" and p25 and relay(s_boot) == "OPEN" and ok_l), ["esp32_serial.log"])

    # ── C: G6 reset while charging ──
    e.ensure_dashboard()
    m = mark()
    card(f"STEP 5/6: TAP THE OWNER CARD {CARD_OK}, then REMOVE it (app START, then the ESP32 is reset while charging).",
         r"\[ui\] screen ACCESS_GRANTED", m)
    ok_start, s_c = app_start()
    m_r = mark()
    reset_esp32()
    wait_serial(r"Wallbox started", m_r, 20)
    ts = boot_telemetry(m_r)
    s_boot, t_boot = it.first_status_after_boot(REJOIN_S)
    ok_l, _, _ = wait_live()
    time.sleep(5)
    s_l = st()
    starts_r = [l for l in serial_lines(m_r) if "cmd START_CHARGING" in l]
    evx = [e.shot("G6_after_reset_while_charging")]
    rec("G6", "ESP32 reset WHILE CHARGING -> safe state, no auto restart", "app START, then ESP32 reset (RTS)",
        "before: CHARGING/CLOSED; after boot OPEN/IDLE; app reconnects; no START",
        f"before reset: state={ch(s_c).get('state')} contactor={relay(s_c)}; serial after boot: state={ch(ts).get('state')} "
        f"contactor={relay(ts)}; Wi-Fi after {t_boot:.0f}s: {ch(s_boot).get('state')}/{relay(s_boot)}; app Live: {ok_l}; "
        f"5 s later {ch(s_l).get('state')}/{relay(s_l)}; START commands after reset: {len(starts_r)}",
        bool(ok_start and ch(s_c).get("state") == "CHARGING" and relay(ts) == "OPEN" and relay(s_l) == "OPEN"
             and not starts_r), evx + ["esp32_serial.log"])

    # ── D: G11 stale / duplicate START, granted-but-no-press ──
    e.ensure_dashboard()
    m = mark()
    card(f"STEP 6/6: TAP THE OWNER CARD {CARD_OK}, then REMOVE it, then wait ~60 s (nothing to press).",
         r"\[ui\] screen ACCESS_GRANTED", m)
    time.sleep(1)
    s_g = st()
    auth = ch(s_g).get("authId")
    dup_id = f"rr-dup-{uuid.uuid4().hex[:8]}"
    a1 = ws_cmd("START_CHARGING", {"authId": "deadbeef"}, dup_id)
    a2 = ws_cmd("START_CHARGING", {"authId": "deadbeef"}, dup_id)
    exp = wait_serial(r"Authorization expired", m, 90)
    a3 = ws_cmd("START_CHARGING", {"authId": auth})
    s_x = st()
    accepted = [l for l in serial_lines(m) if "cmd START_CHARGING -> ok" in l]
    rec("G11", "Stale / duplicate START rejected; granted card without a press never starts",
        "Owner tap, WS START with a wrong authId twice (same command ID), wait 60 s, START with the expired authId",
        "wrong authId → STALE_AUTHORIZATION; same ID again → DUPLICATE; no START accepted; expires to IDLE; expired authId rejected",
        f"authId granted: {auth}; wrong authId → {a1.get('reason')}; replayed ID → {a2.get('reason')}; expired: {bool(exp)}; "
        f"expired authId → {a3.get('reason')}; STARTs accepted: {len(accepted)}; final {ch(s_x).get('state')}/{relay(s_x)}",
        bool(auth and a1.get("reason") == "STALE_AUTHORIZATION" and a2.get("reason") == "DUPLICATE" and exp
             and a3.get("ok") is False and not accepted and relay(s_x) == "OPEN"), ["esp32_serial.log"])


def save():
    with open(os.path.join(e.OUT, "app_logcat.log"), "w", encoding="utf-8") as f:
        f.write(e.adb("logcat", "-d", "-v", "time", "-s", "flutter:*", timeout=60))
    with open(os.path.join(e.OUT, "results.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    with open(os.path.join(e.OUT, "results.md"), "w", encoding="utf-8") as f:
        f.write("| ID | Test | Result | Actual | Limitation |\n|---|---|---|---|---|\n")
        for r in results:
            f.write(f"| {r['id']} | {r['name']} | **{r['result']}** | {r['actual'].replace('|', '/')} | {r['limitation']} |\n")
    n = sum(r["result"] == "PASS" for r in results)
    it.banner(f"DONE: {n}/{len(results)} passed.  Results: {os.path.abspath(e.OUT)}\n"
              "Switch this PC's Wi-Fi back to your usual network. You can close this window.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        traceback.print_exc()
        e.log("RUNNER EXCEPTION - see console")
    finally:
        try:
            cleanup()
        except Exception as ex:
            e.log(f"cleanup error: {ex}")
        save()
        try:
            e.ser.s.close()  # free COM7 before waiting for Enter
        except Exception:
            pass
    input("\nPress Enter to close...")
