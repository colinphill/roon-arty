# On V1.0 boards the two keys may be the other way round
set_property -dict {PACKAGE_PIN J20 IOSTANDARD LVCMOS33} [get_ports key1_n]
set_property -dict {PACKAGE_PIN K21 IOSTANDARD LVCMOS33} [get_ports key2_n]
set_false_path -from [get_ports {key1_n key2_n}]
