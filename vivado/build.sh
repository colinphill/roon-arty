#!/usr/bin/env bash
# Usage: vivado/build.sh top_tone|top_arty
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
mkdir -p "$root/build/$1"; cd "$root/build/$1"
exec vivado -mode batch -nojournal -log vivado.log -source "$root/vivado/build.tcl" -tclargs "$1"
