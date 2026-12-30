# Display data channel to the receiver (EDID)
set_property -dict {PACKAGE_PIN M17 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_scl]
set_property -dict {PACKAGE_PIN M18 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_sda]
set_false_path -from [get_ports {hdmi_tx_scl hdmi_tx_sda}]
set_false_path -to   [get_ports {hdmi_tx_scl hdmi_tx_sda}]
