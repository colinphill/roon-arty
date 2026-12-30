# Display data channel to the receiver (EDID). Not connected on V1.0 boards.
set_property -dict {PACKAGE_PIN K19 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_scl]
set_property -dict {PACKAGE_PIN K20 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports hdmi_tx_sda]
set_false_path -from [get_ports {hdmi_tx_scl hdmi_tx_sda}]
set_false_path -to   [get_ports {hdmi_tx_scl hdmi_tx_sda}]

# USB serial port (CH340)
set_property -dict {PACKAGE_PIN L17 IOSTANDARD LVCMOS33} [get_ports uart_tx]
set_property -dict {PACKAGE_PIN M17 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports uart_rx]
set_false_path -from [get_ports uart_rx]
set_false_path -to   [get_ports uart_tx]

# Ethernet PHY (RTL8211E). Its reset is not wired to the FPGA.
set_property -dict {PACKAGE_PIN G21 IOSTANDARD LVCMOS33} [get_ports eth_mdc]
set_property -dict {PACKAGE_PIN H22 IOSTANDARD LVCMOS33} [get_ports eth_mdio]
set_property -dict {PACKAGE_PIN B19 IOSTANDARD LVCMOS33} [get_ports eth_rxc]
set_property -dict {PACKAGE_PIN A21 IOSTANDARD LVCMOS33} [get_ports eth_rx_ctl]
set_property -dict {PACKAGE_PIN A22 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN A18 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN A19 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[2]}]
set_property -dict {PACKAGE_PIN B20 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[3]}]
set_property -dict {PACKAGE_PIN D21 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports eth_txc]
set_property -dict {PACKAGE_PIN G22 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports eth_tx_ctl]
set_property -dict {PACKAGE_PIN E21 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN F21 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN F22 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[2]}]
set_property -dict {PACKAGE_PIN G20 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[3]}]
create_clock -name eth_rxc -period 8.000 [get_ports eth_rxc]
