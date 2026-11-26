"""Quick end-to-end AUTHENTICATION test with REAL cards:
   card on MFRC522 → ESP32 → authentication → Wi-Fi → Flutter app UI.

Never sends START: the (simulated) contactor must stay OPEN the whole time.
A background watcher polls the ESP32 every 0.5 s and fails the test if the
contactor ever reports CLOSED or the state ever becomes CHARGING.
"""
import json
import os
import threading
import time

import e2e_test as e

CARD_OK = "..E8:06"    # enrolled ("Owner")
CARD_BAD = "..23:07"   # not enrolled
results = []
watch = {"samples": 0, "closed": 0, "charging": 0, "run": True}


def banner(t):
    print("\n" + "=" * 66 + f"\n {t}\n" + "=" * 66, flush=True)


def rec(name, expected, actual, ok, ev):
    results.append({"test": name, "expected": expected, "actual": actual, "result": "PASS" if ok else "FAIL", "evidence": ev})
    print(f"\n   -> {'PASS' if ok else 'FAIL'}: {actual}\n", flush=True)


def watcher():
    while watch["run"]:
        code, t = e.http("GET", "/api/status", timeout=2)
        if code == 200 and t:
            watch["samples"] += 1
            watch["closed"] += t["charging"]["contactor"] != "OPEN"
            watch["charging"] += t["charging"]["state"] == "CHARGING"
        time.sleep(0.5)


def card_flow(name, prompt, want_ui, want_esp):
    """App Start → prompt → user taps card → verify ESP32 + app. Returns (ok, evidence)."""
    e.ensure_dashboard()
    ok_tap = e.tap("START CHARGING") or e.tap("START NEW SESSION")
    ok_prompt, _, _ = e.wait_ui("READY FOR AUTHENTICATION", timeout=15)
    ok_auth, s_req, _ = e.wait_esp(lambda s: s["charging"]["state"] == "AUTH_REQUIRED", 5)
    ev = [e.shot(f"{name}_1_tap_prompt")]
    banner(prompt)
    t0 = time.time()
    seen, ui_hit = [], None
    while time.time() - t0 < 180 and not ui_hit:  # fast UI polling catches the 1.4 s "CARD VERIFIED" screen
        txt = e.ui_text()
        for k in ("VERIFYING CARD", "CARD VERIFIED", "ACCESS DENIED", "READY TO CHARGE"):
            if k in txt and k not in seen:
                seen.append(k)
                print(f"   app shows: {k}  (+{time.time() - t0:.1f}s)", flush=True)
                if k == "VERIFYING CARD":
                    ev.append(e.shot(f"{name}_2_verifying"))
        if want_ui in seen:
            ui_hit = time.time() - t0
            ev.append(e.shot(f"{name}_3_{want_ui.replace(' ', '_').lower()}"))
        time.sleep(0.15)
    serial_evt = next((l for l in reversed(e.ser.lines) if ("RFID_ACCEPTED" in l or "RFID_DENIED" in l)), None)
    det = next((l for l in reversed(e.ser.lines) if "[rfid] card detected" in l), None)
    ok_esp, s, _ = e.wait_esp(want_esp, 6)
    if want_ui == "CARD VERIFIED":
        ok_ready, _, _ = e.wait_ui("READY TO CHARGE", timeout=8)
        ev.append(e.shot(f"{name}_4_ready_to_charge"))
    else:
        ok_ready = True
    e.tap("CANCEL")  # never START
    time.sleep(1.5)
    actual = (f"app Start → ESP32 AUTH_REQUIRED: {ok_auth}; reader: {det}; ESP32 event: {serial_evt}; "
              f"ESP32 state={s and s['charging']['state']} rfid={s and s['charging']['rfid']} contactor={s and s['charging']['contactor']}; "
              f"app screens: {' → '.join(seen)}; '{want_ui}' after {ui_hit and round(ui_hit, 1)} s")
    ok = bool(ok_tap and ok_prompt and ok_auth and ui_hit and ok_esp and ok_ready and s and s["charging"]["contactor"] == "OPEN")
    return ok, actual, ev


def main():
    e.log(f"results → {os.path.abspath(e.OUT)}")
    apk = os.path.join(os.path.dirname(os.path.abspath(__file__)), "smartcharge-e2e.apk")
    e.log("installing test APK: " + e.adb("install", "-r", apk, timeout=240).strip().splitlines()[-1])
    banner("STEP 1: connect this PC's Wi-Fi to  SmartCharge-WB001  (password: see kApPassword in config.h)\n"
           " The test continues automatically.")
    while e.http("GET", "/api/health", timeout=2)[0] != 200:
        time.sleep(2)
    code, h = e.http("GET", "/api/health")
    e.log(f"ESP32 reachable: fw={h.get('fw')} hw={h.get('hw')}")
    e.ser = e.SerialLog()
    threading.Thread(target=watcher, daemon=True).start()

    # Connect the app.
    e.adb("shell", "pm", "clear", e.PKG)
    e.adb("logcat", "-c")
    e.launch_app()
    ok_live, txt, t = e.wait_ui("OPEN DASHBOARD", "Connected", timeout=40)
    ev = [e.shot("A0_app_connected")]
    e.tap("OPEN DASHBOARD")
    ok_dash, _, _ = e.wait_ui("Live", "WB-001", timeout=15)
    rec("App ↔ ESP32 connection", "app connected to the real ESP32 over Wi-Fi (WebSocket), live",
        f"welcome connected in {t:.1f}s: {ok_live}; dashboard Live · WB-001: {ok_dash}; ESP32 RFID backend: {h.get('hw', {}).get('rfidReader')}",
        ok_live and ok_dash and h.get("hw", {}).get("rfid") == "MFRC522", ev)

    ok, actual, ev = card_flow("B_authorized", f"STEP 2: TAP THE ENROLLED CARD ({CARD_OK}) on the reader, then take it away.",
                               "CARD VERIFIED", lambda s: s["charging"]["rfid"] == "AUTHENTICATED" and s["charging"]["state"] == "READY")
    rec("Authorized card", "RFID → ESP32 AUTHENTICATED → app CARD VERIFIED · Welcome, Owner → READY TO CHARGE", actual, ok, ev)

    time.sleep(2)
    ok, actual, ev = card_flow("C_unknown", f"STEP 3: TAP THE OTHER CARD ({CARD_BAD}, not enrolled), then take it away.",
                               "ACCESS DENIED", lambda s: s["charging"]["rfid"] == "DENIED")
    rec("Unknown card", "RFID → ESP32 DENIED → app ACCESS DENIED; charging impossible", actual, ok, ev)

    watch["run"] = False
    time.sleep(0.6)
    rec("No relay/contactor activation", "contactor never CLOSED, never CHARGING during the whole test",
        f"{watch['samples']} ESP32 samples: contactor CLOSED {watch['closed']}×, CHARGING {watch['charging']}×; START never sent",
        watch["samples"] > 20 and watch["closed"] == 0 and watch["charging"] == 0, [])

    with open(os.path.join(e.OUT, "app_logcat.log"), "w", encoding="utf-8") as f:
        f.write(e.adb("logcat", "-d", "-v", "time", "-s", "flutter:*", timeout=60))
    with open(os.path.join(e.OUT, "results.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    n = sum(r["result"] == "PASS" for r in results)
    banner(f"DONE: {n}/{len(results)} passed.  Results: {os.path.abspath(e.OUT)}\n"
           " Switch this PC's Wi-Fi back to 7oda. You can close this window.")


if __name__ == "__main__":
    main()
