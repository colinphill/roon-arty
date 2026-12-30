#!/usr/bin/env bash
# Usage: tb/run.sh <testbench> [testbench...]   (default: all)
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
tests=("$@"); [ $# -eq 0 ] && tests=(tb_pacer tb_core tb_screen tb_top_tone)
status=0
for t in "${tests[@]}"; do
  d="$root/build/sim/$t"; mkdir -p "$d"; cd "$d"
  xvlog -sv --nolog "$root"/rtl/hdmi_pkg.sv $(ls "$root"/rtl/*.sv | grep -vE 'hdmi_pkg|top_player|ps_clk') \
    "$root"/tb/hdmi_codes_pkg.sv "$root"/tb/hdmi_sink.sv "$root"/tb/screen_rig.sv \
    "$root"/tb/ps_clk.sv "$root/tb/$t.sv" \
    "$XILINX_VIVADO/data/verilog/src/glbl.v" | grep -E 'ERROR|WARNING' || true
  xelab --nolog -L unisims_ver -L secureip -timescale 1ns/1ps "$t" glbl -s sim -O3 | grep -E 'ERROR|WARNING' || true
  xsim sim --nolog -R | tee sim.log | grep -vE '^(#|\s*$|\*\*|run|exit|INFO|source|Time res)' || true
  grep -q 'TEST PASSED' sim.log || { echo "$t: FAILED"; status=1; }
done
exit $status
