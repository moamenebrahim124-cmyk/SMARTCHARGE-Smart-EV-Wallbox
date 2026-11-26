"""Reproduce T11 against fake_esp32.py (ws://10.0.2.2:8081 from the emulator)."""
import time

import e2e_test as e


def set_field(label: str, value: str) -> None:
    e.tap(label)
    time.sleep(0.5)
    e.adb("shell", "input", "keyevent", "KEYCODE_MOVE_END")
    for _ in range(3):
        e.adb("shell", "input", "keyevent", *["KEYCODE_DEL"] * 15)
    e.adb("shell", "input", "text", value)
    time.sleep(0.4)


e.adb("shell", "pm", "clear", e.PKG)
e.launch_app()
print("welcome:", e.wait_ui("Connection settings", timeout=20)[0])
e.tap("Connection settings")
time.sleep(1.5)
set_field("192.168.4.1", "10.0.2.2")
set_field("80", "8081")
e.adb("shell", "input", "keyevent", "KEYCODE_BACK")  # hide keyboard
time.sleep(0.8)
e.tap("CONNECT")
time.sleep(2)
e.adb("shell", "input", "keyevent", "KEYCODE_BACK")
ok, txt, _ = e.wait_ui("OPEN DASHBOARD", timeout=20)
print("live on welcome:", ok)
e.tap("OPEN DASHBOARD")
t0 = time.time()
last = None
while time.time() - t0 < 150:
    txt = e.ui_text()
    head = next((p for p in txt.split(" | ") if p.startswith(("Live", "Connecting", "Offline", "No data"))), "?")
    banner = "OFFLINE-BANNER" if "WALLBOX OFFLINE" in txt else ""
    state = f"{head} {banner}".strip()
    if state != last:
        print(f"[{time.time() - t0:5.1f}s app] {state}", flush=True)
        last = state
    time.sleep(1.0)
e.shot("repro_end")
