// Carries single-cycle pulses between clocks. Pulses must be spaced by at
// least four destination clocks.
module cdc_pulse (
  input  logic src_clk,
  input  logic src_pulse,
  input  logic dst_clk,
  output logic dst_pulse
);
  logic tog = 1'b0, tog_s, tog_q = 1'b0;
  always_ff @(posedge src_clk) if (src_pulse) tog <= ~tog;
  cdc_sync u_sync (.clk(dst_clk), .d(tog), .q(tog_s));
  always_ff @(posedge dst_clk) begin
    tog_q     <= tog_s;
    dst_pulse <= tog_s ^ tog_q;
  end
endmodule
