// Multi-flop synchroniser for single-bit levels or Gray-coded buses.
module cdc_sync #(
  parameter int           WIDTH = 1,
  parameter logic [WIDTH-1:0] INIT = '0
) (
  input  logic             clk,
  input  logic [WIDTH-1:0] d,
  output logic [WIDTH-1:0] q
);
  (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] s0 = INIT, s1 = INIT;
  always_ff @(posedge clk) begin
    s0 <= d;
    s1 <= s0;
  end
  assign q = s1;
endmodule
