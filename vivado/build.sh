#!/usr/bin/env bash
# Usage: vivado/build.sh top_tone|top_player [7020] [7010] [hellofpga]   (default: 7020 and 7010)
# 7020 and 7010 are the Arty Z7-20 and Z7-10, which share pins and memory settings.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
top=$1; shift
targets=("$@"); [ $# -eq 0 ] && targets=(7020 7010)
for target in "${targets[@]}"; do
  d="$root/build/${top}_$target"; mkdir -p "$d"; cd "$d"
  vivado -mode batch -nojournal -log vivado.log -source "$root/vivado/build.tcl" -tclargs "$top" "$target"
done
