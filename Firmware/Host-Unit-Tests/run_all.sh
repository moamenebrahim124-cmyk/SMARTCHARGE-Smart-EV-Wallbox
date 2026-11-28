#!/usr/bin/env bash
# Builds and runs every firmware host test with the PC's g++ (no ESP32 needed).
#   cd firmware/test && bash run_all.sh            -> exit 0 only if every suite passes
set -u
cd "$(dirname "$0")"
SRC=../smartcharge_wallbox/src
[ -d "$SRC" ] || SRC=../Main/smartcharge_wallbox/src   # GitHub repo layout (Firmware/Main)
rc=0
run() {  # name, std, run-args, extra sources...
  local name=$1 std=$2 args=$3; shift 3
  echo "===== $name"
  if ! (cd "$name" && g++ -std="$std" -O2 -pthread -I. -I../$SRC "$name.cpp" "$@" -o t); then
    echo "BUILD FAILED: $name"; rc=1; return
  fi
  (cd "$name" && ./t $args > out.txt 2>&1); local r=$?
  tail -n 3 "$name/out.txt"
  [ $r -eq 0 ] || { echo "SUITE FAILED: $name (exit $r)"; rc=1; }
}
# Inputs as in Run 7 (edge_ai/reports/native_run7.log): SIM-stream reference + one real bench window.
SIMCSV=../../../edge_ai/reports/sim_stream_expected.csv
BENCH=../../test_results/sensor_dump_rewired.csv
# GitHub repo layout: same files under Edge-AI/Evaluation and Datasets/Real_Bench_Captures.
[ -f "${SIMCSV#../}" ] || SIMCSV=../../../Edge-AI/Evaluation/sim_stream_expected.csv
[ -f "${BENCH#../}" ] || BENCH=../../../Datasets/Real_Bench_Captures/sensor_dump_rewired.csv
run test_channel_validity c++14 ""
run test_ct_config        c++14 ""
run test_comm_link        c++14 ""
run test_undervoltage     c++14 ""
run test_load_manager     c++14 ""
run test_relay_logic      c++14 ""
run test_gpio_map         c++14 ""
run test_welded_contactor c++14 ""
run test_coil_interlock   c++14 ""
run test_coil_guard_timing c++14 ""
run test_lan_url         c++14 ""
run test_power_calc       c++17 "$BENCH" ../$SRC/metering/PowerCalculator.cpp
run test_ct_noise         c++17 ""        ../$SRC/metering/PowerCalculator.cpp
run test_ct_scaling       c++17 ""        ../$SRC/metering/PowerCalculator.cpp
run test_noise_gate       c++17 ""        ../$SRC/metering/PowerCalculator.cpp
run test_harmonic_rms     c++17 ""
run test_quiet_bus        c++17 ""
run test_mains_presence  c++17 ""        ../$SRC/metering/PowerCalculator.cpp
run test_anomaly          c++14 "$SIMCSV" ../$SRC/anomaly/AnomalyDetector.cpp ../$SRC/anomaly/AnomalyFeatures.cpp ../$SRC/anomaly/AnomalyDataSource.cpp
echo "===== test_build_profiles"
if ! bash test_build_profiles/test_build_profiles.sh > test_build_profiles/out.txt 2>&1; then
  echo "SUITE FAILED: test_build_profiles"; rc=1
fi
tail -n 3 test_build_profiles/out.txt
echo
[ $rc -eq 0 ] && echo "ALL FIRMWARE HOST SUITES PASSED" || echo "SOME SUITES FAILED"
exit $rc
