"""TFT display self-recovery test (serial, COM7), real-RFID wallbox firmware.

usage:
  python tft_recovery_test.py          # healthy watch + glitch recovery at the prompt
  python tft_recovery_test.py card     # + glitch while "Access Granted" is shown (tap the enrolled card)

The glitch is `tft glitch`: a panel software reset (SWRESET 0x01). The panel
returns to power-on defaults (white screen) exactly like after a glitch on its
reset/supply lines. The firmware must detect it, re-initialize the panel and
redraw the current screen - without resetting the ESP32, without changing the
wallbox state and without disturbing the RFID reader. Never sends START.
"""
import sys
import time

from tft_ui_test import Esp, check, contactor_open, results, contactor_samples

REBOOT = r"SmartCharge Wallbox\s+fw"


def state(esp):
    t = esp.telemetry()
    c = t["charging"] if t else {}
    return (c.get("state"), c.get("rfid"), c.get("contactor"))


def glitch_and_recover(esp, label, want_screen):
    before = state(esp)
    m = esp.mark()
    esp.send("tft glitch")
    rec = esp.wait(r"\[ui\] display recovered", m, 15)
    redraw = esp.wait(rf"screen {want_screen} redrawn", m, 1)
    rebooted = esp.wait(REBOOT, m, 0.5)
    after = state(esp)
    mism = [t for _, t in esp.lines[m:] if "display check mismatch" in t]
    ok_c, c = contactor_open(esp, f"after {label} recovery")
    check(f"Glitch at {label}: detected, re-initialized, '{want_screen}' redrawn",
          bool(rec and redraw) and not rebooted,
          f"{len(mism)} mismatch check(s) -> {rec}; ESP32 reboot: {'YES' if rebooted else 'no'}")
    check(f"Glitch at {label}: wallbox state unchanged", before == after and ok_c,
          f"before={before} after={after}; {c}")
    m2 = esp.mark()
    esp.send("tft health")
    h = esp.wait(r"\[ui\] health:", m2, 4)
    check(f"Glitch at {label}: panel healthy after recovery", bool(h and "health: OK" in h), h or "no report")


def main():
    esp = Esp()
    esp.reset()
    regs = esp.wait(r"\[ui\] panel regs", 0, 15)
    prompt = esp.wait(r"\[ui\] screen SCAN_PROMPT", 0, 20)
    esp.wait(r"\[api\] ready", 0, 20)
    check("Boot: panel verified, prompt drawn", bool(regs and prompt), f"{regs}; {prompt}")

    # 1. Healthy display: monitored, never re-initialized.
    m = esp.mark()
    time.sleep(12)
    esp.send("tft health")
    h = esp.wait(r"\[ui\] health:", m, 4)
    noise = [t for _, t in esp.lines[m:] if "mismatch" in t or "re-initializing" in t]
    check("Healthy display is not re-initialized (12 s, ~6 checks)",
          bool(h and "health: OK" in h and "recoveries=0" in h) and not noise,
          f"{h}; unexpected: {noise or 'none'}")

    # 2. Glitch while idle at the prompt.
    glitch_and_recover(esp, "SCAN_PROMPT", "SCAN_PROMPT")

    # 3. RFID reader undisturbed by the recovery.
    m = esp.mark()
    esp.send("rfid diag")
    d = esp.wait(r"\[rfid-diag\] RESULT", m, 8)
    check("RFID reader still OK after recovery", bool(d and "SPI link OK" in d), d or "no diag result")

    # 4. Optional: glitch while 'Access Granted' is shown.
    if len(sys.argv) > 1 and sys.argv[1] == "card":
        esp.wait(r"\[rfid\] reader ready", m, 5)
        print("\n>>> TAP THE ENROLLED CARD now (waiting up to 120 s), then remove it.\n", flush=True)
        m = esp.mark()
        g = esp.wait(r"\[ui\] screen ACCESS_GRANTED", m, 120)
        if g:
            time.sleep(1)
            glitch_and_recover(esp, "ACCESS_GRANTED", "ACCESS_GRANTED")
        else:
            check("Glitch at ACCESS_GRANTED", False, "no card tapped within 120 s (step not run)")

    stats = [t for _, t in esp.lines if t.startswith("[stat]")]
    bad = [t for t in stats if "contactor=OPEN" not in t]
    check("Relay/contactor never activated",
          contactor_samples["closed"] == 0 and not bad and contactor_samples["n"] > 0,
          f"{contactor_samples['n']} telemetry samples, CLOSED/CHARGING {contactor_samples['closed']}x; "
          f"{len(stats)} [stat] lines, {len(bad)} not OPEN; START never sent")
    esp.run = False
    n = sum(ok for _, ok, _ in results)
    print("=" * 70)
    for name, ok, _ in results:
        print(f"  {'PASS' if ok else 'FAIL'}  {name}")
    print(f"  => {n}/{len(results)} passed")


if __name__ == "__main__":
    main()
