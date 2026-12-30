# The AXI and pixel clocks share a source but have no useful phase relation, so
# treat them as unrelated. Every crossing is a two-flop synchroniser, a
# Gray-coded pointer, or configuration held static while audio is off, so bound
# the skew and leave hold unchecked.
set aclk [get_clocks -of_objects [get_pins u_ps7/inst/PS7_i/FCLKCLK[0]]]
set pclk [get_clocks -of_objects [get_pins u_phy/u_clk/u_buf_p/O]]
set_max_delay -datapath_only -from $aclk -to $pclk 10.0
set_max_delay -datapath_only -from $pclk -to $aclk 10.0
