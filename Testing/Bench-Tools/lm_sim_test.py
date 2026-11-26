"""House load management — simulation test (COM7).

Firmware: sim build (-DRFID_BACKEND=0 -DMETER_BACKEND=0), RELAY_HW_DISABLED=1.
House current comes from `house sim <A>` (the house CT is not on the house main
yet). Default limit 40 A -> resume below 40-16-4 = 20 A.

usage:  python lm_sim_test.py          (~5 min, no user action)
Results: test_results/run_lm_<timestamp>/ (log.txt, results.json)
"""
import json
import os
import re
import sys
import threading
import time

import serial

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
OUT = os.path.join(os.path.dirname(__file__), "..", "test_results", time.strftime("run_lm_%Y%m%d_%H%M%S"))
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "log.txt"), "w", encoding="utf-8")
results = []


class Esp:
    def __init__(self):
        self.s = serial.Serial(); self.s.port, self.s.baudrate, self.s.timeout = "COM7", 115200, 0.1
        self.s.dtr = self.s.rts = False; self.s.open()
        self.lines, self.lock, self.run, self.high = [], threading.Lock(), True, []
        self.cid = 0
        threading.Thread(target=self._rx, daemon=True).start()

    def _rx(self):
        buf = b""
        while self.run:
            buf += self.s.read(4096)
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                t = raw.decode("utf-8", "replace").rstrip("\r")
                LOG.write(f"{time.strftime('%H:%M:%S')} {t}\n"); LOG.flush()
                if "gpio12=1" in t: self.high.append(t)
                with self.lock: self.lines.append(t)

    def mark(self):
        with self.lock: return len(self.lines)

    def wait(self, pat, timeout, m):
        rx, end = re.compile(pat), time.time() + timeout
        while time.time() < end:
            with self.lock: seg = self.lines[m:]
            for t in seg:
                if rx.search(t): return t
            time.sleep(0.05)
        return None

    def send(self, c): self.s.write((c + "\n").encode())

    def status(self):
        m = self.mark(); self.send("status")
        t = self.wait(r'^\{"v":1,"type":"telemetry"', 3, m)
        return json.loads(t) if t else {}

    def cmd(self, name, args=None):
        self.cid += 1
        m = self.mark()
        self.send("json " + json.dumps({"v": 1, "type": "cmd", "id": f"lm-{self.cid}", "cmd": name, "args": args or {}}))
        t = self.wait(r'"type":"ack"', 3, m)
        return json.loads(t) if t else {}


def rec(item, ok, detail=""):
    results.append({"item": item, "result": "PASS" if ok else "FAIL", "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {item}  {detail}", flush=True)


def lm(st): return st.get("loadManagement", {})
def state(st): return st.get("charging", {}).get("state")


def wait_state(e, pred, timeout):
    end = time.time() + timeout
    while time.time() < end:
        st = e.status()
        if pred(st): return st
        time.sleep(0.5)
    return e.status()


def authorize(e):
    m = e.mark(); e.send("rfid ok")
    e.wait(r"RFID_ACCEPTED", 5, m)
    time.sleep(0.3)
    return e.status().get("charging", {}).get("authId")


def main():
    e = Esp()
    m = e.mark(); e.s.rts = True; time.sleep(0.15); e.s.rts = False
    e.wait(r"\[api\] ready", 30, m); time.sleep(3)
    e.send("house limit 40"); time.sleep(0.5)
    e.send("load 16"); time.sleep(0.3)  # simulated EV draws 16 A when the contactor is closed

    # A — no house reading: START refused, reason shown
    st = e.status()
    rec("A1 boot: LM UNAVAILABLE with reason", lm(st).get("state") == "UNAVAILABLE" and "House CT" in lm(st).get("reason", ""),
        str(lm(st)))
    auth = authorize(e)
    ack = e.cmd("START_CHARGING", {"authId": auth})
    rec("A2 START refused: HOUSE_CT_UNAVAILABLE", ack.get("ok") is False and ack.get("reason") == "HOUSE_CT_UNAVAILABLE", str(ack))
    e.cmd("CANCEL_AUTHORIZATION")

    # B — house 10 A: OK only after 60 s sustained low
    t0 = time.time(); e.send("house sim 10")
    time.sleep(50); st = e.status()
    rec("B1 house 10 A for 50 s: still UNAVAILABLE (needs 60 s)", lm(st).get("state") == "UNAVAILABLE", str(lm(st).get("state")))
    st = wait_state(e, lambda s: lm(s).get("state") == "OK", 20)
    rec("B2 LM OK after ~60 s below 20 A", lm(st).get("state") == "OK", f"after {time.time() - t0:.0f} s, house={lm(st).get('houseCurrentA')}")
    auth = authorize(e)
    ack = e.cmd("START_CHARGING", {"authId": auth})
    st = e.status()
    rec("B3 START accepted -> CHARGING", ack.get("ok") is True and state(st) == "CHARGING", f"{ack} state={state(st)}")

    # C — overload: pause after 5 consecutive windows
    time.sleep(3)
    m = e.mark(); t0 = time.time(); e.send("house sim 45")
    t = e.wait(r"Charging paused by load management", 5, m); dt = time.time() - t0
    st = e.status()
    rec(f"C1 house 45 A > 40 A: PAUSED after {dt:.2f} s (5 windows ~1.2 s)",
        bool(t) and 0.8 <= dt <= 3.0 and state(st) == "PAUSED" and lm(st).get("pausedByLM") is True, f"{t}")
    rec("C2 relay logic OFF on pause", bool(e.wait(r"\[relay\] OFF", 1, m)), "")
    t_pause = time.time()

    # D — load drops at once: LM OK after 60 s, but resume waits for 2 min since the last switch
    e.send("house sim 15")
    st = wait_state(e, lambda s: lm(s).get("state") == "OK", 70)
    t_ok = time.time() - t_pause
    rec(f"D1 house 15 A: LM OK after {t_ok:.0f} s (60 s hold)", lm(st).get("state") == "OK" and 58 <= t_ok <= 66, "")
    time.sleep(3); st = e.status()
    rec("D2 LM OK but < 2 min since last switch: still PAUSED", state(st) == "PAUSED", f"state={state(st)} t={time.time() - t_pause:.0f} s")
    m = e.mark()
    t = e.wait(r"Charging resumed by load management", 70, m); t_res = time.time() - t_pause
    st = e.status()
    rec(f"D3 auto-resume at {t_res:.0f} s after the pause (min 120 s)", bool(t) and 119 <= t_res <= 126 and state(st) == "CHARGING",
        f"{t}")

    # E — house CT becomes invalid while charging
    time.sleep(2)
    m = e.mark(); t0 = time.time(); e.send("house sim invalid")
    t = e.wait(r"Charging paused by load management", 6, m); dt = time.time() - t0
    st = e.status()
    rec(f"E1 house CT invalid while charging: paused after {dt:.1f} s (8 windows), reason shown",
        bool(t) and lm(st).get("state") == "UNAVAILABLE" and state(st) == "PAUSED" and lm(st).get("reason"), f"{lm(st).get('reason')}")
    ack = e.cmd("RESUME_CHARGING")
    rec("E2 manual resume refused while UNAVAILABLE", ack.get("ok") is False and ack.get("reason") == "HOUSE_CT_UNAVAILABLE", str(ack))

    # F — hysteresis: 25 A is below the limit but above limit-16-4 -> stays paused
    e.send("house sim 25")
    time.sleep(70); st = e.status()
    rec("F1 hysteresis: 25 A for 70 s keeps charging paused", state(st) == "PAUSED" and lm(st).get("state") != "OK",
        f"LM={lm(st).get('state')} state={state(st)}")

    # G — limit is configurable + persisted
    e.send("house limit 32"); time.sleep(0.5); st = e.status()
    rec("G1 house limit 32 A -> resume below 12 A", lm(st).get("limitA") == 32 and lm(st).get("resumeBelowA") == 12, str(lm(st)))
    e.send("house limit 40"); time.sleep(0.3)

    # End
    ack = e.cmd("STOP_CHARGING"); st = e.status()
    rec("H1 STOP from PAUSED -> COMPLETED", ack.get("ok") is True and state(st) == "COMPLETED", f"{ack} state={state(st)}")
    e.send("house sim off")
    m = e.mark(); t = e.wait(r"\[stat\]", 12, m)
    rec("H2 GPIO12 never HIGH during the run", not e.high and bool(t) and "gpio12=0" in t, f"{len(e.high)} HIGH lines")
    e.run = False
    print(f"\n{sum(r['result'] == 'PASS' for r in results)}/{len(results)} PASS   {OUT}")
    json.dump(results, open(os.path.join(OUT, "results.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
