#!/usr/bin/env bash
# Usage: vivado/build.sh top_tone|top_arty [7020|7010]   (default: both chips)
# The Arty Z7-10 and Z7-20 share pins and memory settings; only the chip differs.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
top=$1; shift
chips=("$@"); [ $# -eq 0 ] && chips=(7020 7010)
for chip in "${chips[@]}"; do
  d="$root/build/${top}_$chip"; mkdir -p "$d"; cd "$d"
  vivado -mode batch -nojournal -log vivado.log -source "$root/vivado/build.tcl" -tclargs "$top" "$chip"
done
