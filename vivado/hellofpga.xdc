# HelloFPGA (HelloZynq) XC7Z020-CLG484 pins used by both images.
# Source: schematic V2.0 and pin tables, https://gitee.com/GLSZ/LXB-ZYNQ
# TMDS_33 suits the board: each line has a 50 ohm pull-up to 3.3 V before its coupling capacitor.
set_property -dict {PACKAGE_PIN N22 IOSTANDARD TMDS_33} [get_ports hdmi_tx_clk_p]
set_property -dict {PACKAGE_PIN P22 IOSTANDARD TMDS_33} [get_ports hdmi_tx_clk_n]
set_property -dict {PACKAGE_PIN M21 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_p[0]}]
set_property -dict {PACKAGE_PIN M22 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_n[0]}]
set_property -dict {PACKAGE_PIN L21 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_p[1]}]
set_property -dict {PACKAGE_PIN L22 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_n[1]}]
set_property -dict {PACKAGE_PIN J21 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_p[2]}]
set_property -dict {PACKAGE_PIN J22 IOSTANDARD TMDS_33} [get_ports {hdmi_tx_d_n[2]}]

# Hot plug detect. V1.0 boards leave this pin unconnected; the pull-up then
# reads as "receiver present", so they play too.
set_property -dict {PACKAGE_PIN L19 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_hpd]

set_property -dict {PACKAGE_PIN P20 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P21 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_false_path -to   [get_ports {led[*]}]
set_false_path -from [get_ports hdmi_tx_hpd]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
