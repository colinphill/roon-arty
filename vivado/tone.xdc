# FCLK_CLK0, with the jitter that Vivado's own processor IP assumes
create_clock -name clk_fpga_0 -period 10.000 [get_pins -hier -filter {NAME =~ *u_ps/u_ps7/FCLKCLK[0]}]
set_input_jitter clk_fpga_0 0.3
