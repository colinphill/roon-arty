#!/usr/bin/env bash
# Load the stand-alone tone design over USB-JTAG, for whichever chip is found.
# Lost at power-off.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
t=$(mktemp -d); cat > "$t/p.tcl" <<T
open_hw_manager
connect_hw_server
open_hw_target
set d [lindex [get_hw_devices xc7z0*] 0]
regexp {xc7z(\d+)} \$d - size
set_property PROGRAM.FILE $root/build/top_tone_7\${size}/top_tone.bit \$d
program_hw_devices \$d
T
cd "$t" && vivado -mode batch -nojournal -nolog -source p.tcl
