// The processor's FCLK_CLK0 (100 MHz) and its reset, for designs that use
// nothing else of the processor. tb/ps_clk.sv replaces this in simulation.
module ps_clk (
  output logic clk100,
  output logic rst_n      // asynchronous
);
  logic [3:0] fclk, frst_n;
  PS7 u_ps7 (.FCLKCLK(fclk), .FCLKRESETN(frst_n));
  BUFG u_buf (.I(fclk[0]), .O(clk100));
  assign rst_n = frst_n[0];
endmodule
