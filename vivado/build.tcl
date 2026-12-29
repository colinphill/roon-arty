# vivado -mode batch -source vivado/build.tcl -tclargs top_tone|top_arty 7010|7020
set top  [lindex $argv 0]
set chip [lindex $argv 1]
set part xc7z[string range $chip 1 end]clg400-1
set root [file normalize [file dirname [info script]]/..]
set out  $root/build/${top}_$chip
file mkdir $out
set_param general.maxThreads 8
create_project -in_memory -part $part
set_property target_language Verilog [current_project]

read_verilog -sv [concat $root/rtl/hdmi_pkg.sv \
  [lsearch -all -inline -not -glob [glob $root/rtl/*.sv] */hdmi_pkg.sv]]

if {$top eq "top_arty"} {
  source $root/vivado/ps7_board.tcl
  file delete -force $out/ip
  file mkdir $out/ip
  create_ip -name processing_system7 -vendor xilinx.com -library ip -version 5.5 \
    -module_name arty_ps7 -dir $out/ip
  set known [list_property [get_ips arty_ps7]]
  set cfg {}
  foreach {k v} $ps7_board {
    set k CONFIG.[regsub {^CONFIG\.} $k {}]
    if {$k in $known} {lappend cfg $k $v} else {puts "skipping unknown $k"}
  }
  set_property -dict $cfg [get_ips arty_ps7]
  set_property -dict {
    CONFIG.PCW_USE_M_AXI_GP0 1
    CONFIG.PCW_USE_S_AXI_HP0 1
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH 64
    CONFIG.PCW_USE_S_AXI_HP2 1
    CONFIG.PCW_S_AXI_HP2_DATA_WIDTH 64
    CONFIG.PCW_NUM_F2P_INTR_INPUTS 2
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 100
    CONFIG.PCW_EN_CLK0_PORT 1
    CONFIG.PCW_EN_RST0_PORT 1
    CONFIG.PCW_USE_FABRIC_INTERRUPT 1
    CONFIG.PCW_IRQ_F2P_INTR 1
    CONFIG.PCW_I2C0_PERIPHERAL_ENABLE 1
    CONFIG.PCW_I2C0_I2C0_IO EMIO
    CONFIG.PCW_TTC0_PERIPHERAL_ENABLE 0
  } [get_ips arty_ps7]
  generate_target all [get_ips arty_ps7]
  synth_ip [get_ips arty_ps7]
}

read_xdc $root/vivado/pins_common.xdc
read_xdc $root/vivado/$top.xdc
if {$top eq "top_arty"} {set_property PROCESSING_ORDER LATE [get_files $top.xdc]}

synth_design -top $top -part $part
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force $out/$top.dcp

report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/util.rpt
report_cdc -details   -file $out/cdc.rpt
report_drc            -file $out/drc.rpt
report_methodology    -file $out/methodology.rpt
report_clocks         -file $out/clocks.rpt

set wns [get_property SLACK [get_timing_paths -setup]]
set whs [get_property SLACK [get_timing_paths -hold]]
puts "RESULT $top $chip WNS=$wns WHS=$whs"
if {$wns < 0 || $whs < 0} {error "timing not met"}
# Most of the chip is empty, so this makes the file far smaller and quicker to load
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force $out/$top.bit
puts "RESULT $top $chip bitstream written"
