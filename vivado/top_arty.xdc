# Display data channel to the receiver (EDID)
set_property -dict {PACKAGE_PIN M17 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_scl]
set_property -dict {PACKAGE_PIN M18 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_sda]
set_false_path -from [get_ports {hdmi_tx_scl hdmi_tx_sda}]
set_false_path -to   [get_ports {hdmi_tx_scl hdmi_tx_sda}]

# The AXI and pixel clocks are unrelated. Every crossing is a two-flop
# synchroniser, a Gray-coded pointer, or configuration held static while audio
# is off, so bound the skew and leave hold unchecked.
set aclk [get_clocks -of_objects [get_pins u_ps7/inst/PS7_i/FCLKCLK[0]]]
set pclk [get_clocks -of_objects [get_pins u_phy/u_clk/u_buf_p/O]]
set_max_delay -datapath_only -from $aclk -to $pclk 10.0
set_max_delay -datapath_only -from $pclk -to $aclk 10.0
