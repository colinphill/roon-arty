#!/usr/bin/env bash
# Load the tone design over USB-JTAG, for whichever chip is found. Lost at power-off.
# Set the boot jumper to JTAG. The design's clock comes from the processor, so this sets up the
# processor too, with the ps7_init.tcl that "vivado/build.sh top_player" generates.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set +u; source "${XILINX_SETTINGS:-/opt/eda/AMD/2025.2.1/Vivado/settings64.sh}"; set -u
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cat > "$t/p.tcl" <<T
connect
after 1000
set fpga [lindex [targets -target-properties -filter {name =~ "xc7z0*"}] 0]
if {![regexp {xc7z(\d+)} [dict get \$fpga name] - size]} {error "no Zynq found"}
set bit  $root/build/top_tone_7\$size/top_tone.bit
set init $root/build/top_player_7\$size/ip/player_ps7/ps7_init.tcl
foreach f [list \$bit \$init] {if {![file exists \$f]} {error "\$f is missing: run vivado/build.sh"}}
targets -set -filter {name =~ "APU*"}
rst -system
after 3000
targets -set -filter {name =~ "xc7z0*"}
fpga -file \$bit
targets -set -filter {name =~ "APU*"}
source \$init
ps7_init
ps7_post_config
puts "Tone design running on the xc7z\$size"
T
xsdb "$t/p.tcl"
