#!/usr/bin/env bash
# Build-profile isolation (compile-time): which macro combinations config.h
# accepts. A relay-live build (the coil can be energized) must never contain
# simulated sensors or simulated RFID, and the commissioned profile must need
# the signed hardware checklist. Uses the host g++ in syntax-only mode.
#   bash test_build_profiles.sh  -> exit 0 only if every case behaves as expected
set -u
cd "$(dirname "$0")"
SKETCH=../../smartcharge_wallbox
[ -d "$SKETCH" ] || SKETCH=../../Main/smartcharge_wallbox   # GitHub repo layout (Firmware/Main)
SRC=$SKETCH/src
TU=$(mktemp -d)/tu.cpp
printf '#include "config.h"\nint main(){return 0;}\n' > "$TU"
pass=0; fail=0
expect() {  # expect ok|fail "description" flags...
  local want=$1 what=$2; shift 2
  if g++ -std=c++14 -fsyntax-only -I"$SRC" "$@" "$TU" 2>/dev/null; then got=ok; else got=fail; fi
  if [ "$got" = "$want" ]; then pass=$((pass+1)); echo "PASS  $what"; else fail=$((fail+1)); echo "FAIL  $what (expected $want, got $got)"; fi
}
expect ok   "default build: relay hardware-disabled"
expect ok   "default build with simulated meter + simulated RFID (CI)" -DMETER_BACKEND=0 -DRFID_BACKEND=0
expect fail "relay enabled without a profile"                         -DRELAY_HW_DISABLED=0
expect ok   "DEMO profile (approved demo)"                            -DRELAY_HW_DISABLED=0 -DDEMO_MODE=1
expect fail "DEMO profile with simulated meter"                       -DRELAY_HW_DISABLED=0 -DDEMO_MODE=1 -DMETER_BACKEND=0
expect fail "DEMO profile with simulated RFID"                        -DRELAY_HW_DISABLED=0 -DDEMO_MODE=1 -DRFID_BACKEND=0
expect fail "commissioned profile without signed checklist"           -DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1
expect fail "commissioned profile with checklist flag != 1"           -DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=0
expect ok   "commissioned profile with signed checklist"              -DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1
expect fail "commissioned profile with simulated meter"               -DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1 -DMETER_BACKEND=0
expect fail "commissioned profile with simulated RFID"                -DRELAY_HW_DISABLED=0 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1 -DRFID_BACKEND=0
expect fail "commissioned profile with relay still disabled"          -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1
expect fail "DEMO and commissioned together"                          -DRELAY_HW_DISABLED=0 -DDEMO_MODE=1 -DMAINS_COMMISSIONED=1 -DHW_CHECKLIST_SIGNED=1
expect ok   "house CT build (HOUSE_CT_INSTALLED=1, not the default)"   -DHOUSE_CT_INSTALLED=1
expect ok   "CT noise filter build (CT_NOISE_FILTER=1, not the default)"  -DCT_NOISE_FILTER=1

# Source-level isolation: only RelayController writes the relay pin, and the
# relay-live builds carry no simulation hooks / meter test injection.
src_check() {  # src_check "description" command...
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS  $what"; else fail=$((fail+1)); echo "FAIL  $what"; fi
}
writers=$(grep -rln "digitalWrite(cfg::kRelayPin\|digitalWrite(12\|pinMode(cfg::kRelayPin" "$SRC" $SKETCH/*.ino | sed 's#.*/##' | sort -u | tr '\n' ' ')
src_check "only hal/RelayController.h drives GPIO12 (found: $writers)" test "$writers" = "RelayController.h "
src_check "simulation hooks are null in relay-live builds" grep -q "RELAY_LIVE ? nullptr : &simHooks" $SKETCH/smartcharge_wallbox.ino
src_check "meter test injection compiled out of relay-live builds" grep -q "#if !RELAY_LIVE" $SKETCH/smartcharge_wallbox.ino
src_check "house sim refused in relay-live builds" grep -q 'n >= 3 && t\[1\] == "sim" && RELAY_LIVE' "$SRC/net/SerialConsole.cpp"
src_check "relay-live feedback is inferred from the coil output (not the simulated plant)" grep -q "return relay_.outputHigh(); }  // INFERRED" "$SRC/hal/RelayContactor.h"
src_check "default build: ZMPT101B installed (owner-confirmed 2026-11-26)" grep -q "^#define VOLTAGE_SENSOR_INSTALLED 1$" "$SRC/config.h"
src_check "commissioned build stops the session cleanly before the coil backstop" grep -q "kCommissionedMaxSessionMs) {" "$SRC/core/WallboxController.cpp"
src_check "house CT disabled by default (GPIO36 never read)" grep -q "^#define HOUSE_CT_INSTALLED 0$" "$SRC/config.h"
src_check "CT noise filter disabled by default" grep -q "^#define CT_NOISE_FILTER 0$" "$SRC/config.h"
src_check "house CT calibration is guarded (no unguarded cal i2 path)" grep -q 'a == "v" || a == "i1" || a == "i2"' $SKETCH/smartcharge_wallbox.ino
src_check "AI-origin gate present in the command dispatcher" grep -q "origin::refuse(id, cmd)" "$SRC/net/Protocol.cpp"
src_check "v1.8.0 card-tap START only in the no-load (DEMO_MODE) build, via startCharging()" grep -q "const Reject r = startCharging(id);" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 rfid diag reachable before the simulation gate" python -c "import sys; s=open(sys.argv[1]).read(); d=s.find('t[1] == \"diag\"'); g=s.find('!sim_)'); sys.exit(0 if 0 <= d < g else 1)" "$SRC/net/SerialConsole.cpp"
src_check "v1.8.0 RFID antenna check before AntennaOff in initChip" grep -q "const bool antennaOk" "$SRC/hal/Mfrc522RfidReader.cpp"
src_check "v1.8.0 no-current session end disabled in the no-load build" grep -q "if (!DEMO_MODE \&\& i < cfg::kNoLoadCurrentA)" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 card-stop hold-off after START (one tap read twice)" grep -q "elapsedMoreThan(millis(), startedMs_, cfg::kCardStopHoldoffMs)" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 READY retap retry only in the no-load build" python -c "import sys; s=open(sys.argv[1]).read(); i=s.find('state_ == ChargingState::Ready && guard_.isOwner'); sys.exit(0 if i > 0 and s.rfind('#if DEMO_MODE', 0, i) > s.rfind('#endif', 0, i) else 1)" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 overcurrent on the raw broadband path" grep -q "if (iRaw > cfg_.currentLimitA + cfg::kOvercurrentMarginA)" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 welded-contactor detection on the raw path" grep -q "m_.currentValid, iFault, weldThr" "$SRC/core/WallboxController.cpp"
src_check "v1.8.0 no Below Noise Floor text on the TFT" bash -c "! grep -qi 'below noise floor\|<floor' $SRC/ui/DisplayUi.cpp"
src_check "v1.8.0 telemetry sends 0.0 A below the gate" grep -q 'mm\["currentA"\] = 0.0f;' "$SRC/net/Protocol.cpp"
src_check "v1.8.0 gate capped at 1.0 A" grep -q "constexpr float kGateMaxA = 1.0f;" "$SRC/metering/CtNoiseFloor.h"

echo
echo "$pass/$((pass+fail)) checks passed"
[ $fail -eq 0 ]
