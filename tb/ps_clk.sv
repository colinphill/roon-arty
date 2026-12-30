// Stands in for rtl/ps_clk.sv, which has no simulation model. As on the board,
// the clock is absent at first, then runs at another rate, and reaches 100 MHz
// before the reset is released.
`timescale 1ns/1ps
module ps_clk (
  output logic clk100 = 0,
  output logic rst_n = 0
);
  realtime half = 15;
  initial begin
    #500;
    fork forever #half clk100 = ~clk100; join_none
    #2us half = 5;
    #1us rst_n = 1;
  end
endmodule
