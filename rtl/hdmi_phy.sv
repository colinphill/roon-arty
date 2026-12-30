// Clocks, pixel-domain reset and the four TMDS lanes.
module hdmi_phy (
  input  logic            clk100,
  input  logic            rst_n,     // asynchronous
  output logic            pclk,
  output logic            prst,
  output logic            locked,
  input  logic [2:0][9:0] tmds,
  output logic            hdmi_clk_p, hdmi_clk_n,
  output logic [2:0]      hdmi_d_p, hdmi_d_n
);
  logic sclk;
  clk_gen u_clk (.clk100, .rst(~rst_n), .pclk, .sclk, .locked);

  // Asserts at once, releases 8 clocks after lock.
  (* ASYNC_REG = "TRUE" *) logic [7:0] sr = '1;
  always_ff @(posedge pclk or negedge locked) begin
    if (!locked) sr <= '1;
    else         sr <= {sr[6:0], 1'b0};
  end
  assign prst = sr[7];

  for (genvar i = 0; i < 3; i++) begin : g_lane
    tmds_serializer u_ser (
      .pclk, .sclk, .rst(prst), .d(tmds[i]), .tx_p(hdmi_d_p[i]), .tx_n(hdmi_d_n[i]));
  end
  tmds_serializer u_ser_clk (
    .pclk, .sclk, .rst(prst), .d(10'b0000011111), .tx_p(hdmi_clk_p), .tx_n(hdmi_clk_n));
endmodule
