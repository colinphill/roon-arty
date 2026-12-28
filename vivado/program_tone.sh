#!/usr/bin/env bash
# Load the stand-alone tone image over USB-JTAG. Lost at power-off.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bit=${1:-$root/build/top_tone/top_tone.bit}
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
t=$(mktemp -d); cat > "$t/p.tcl" <<T
open_hw_manager
connect_hw_server
open_hw_target
set d [lindex [get_hw_devices xc7z020*] 0]
set_property PROGRAM.FILE {$bit} \$d
program_hw_devices \$d
T
cd "$t" && vivado -mode batch -nojournal -nolog -source p.tcl
