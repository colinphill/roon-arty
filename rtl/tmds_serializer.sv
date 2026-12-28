// 10:1 DDR serialiser and TMDS output buffer for one lane, LSB first (5.4.1).
module tmds_serializer (
  input  logic       pclk,
  input  logic       sclk,
  input  logic       rst,       // synchronous to pclk
  input  logic [9:0] d,
  output logic       tx_p,
  output logic       tx_n
);
  logic s1, s2, q;

  OSERDESE2 #(
    .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
    .SERDES_MODE("MASTER"), .TRISTATE_WIDTH(1)
  ) u_m (
    .OQ(q), .OFB(), .TQ(), .TFB(), .TBYTEOUT(), .SHIFTOUT1(), .SHIFTOUT2(),
    .CLK(sclk), .CLKDIV(pclk), .RST(rst), .OCE(1'b1), .TCE(1'b0),
    .D1(d[0]), .D2(d[1]), .D3(d[2]), .D4(d[3]),
    .D5(d[4]), .D6(d[5]), .D7(d[6]), .D8(d[7]),
    .SHIFTIN1(s1), .SHIFTIN2(s2),
    .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .TBYTEIN(1'b0));

  OSERDESE2 #(
    .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
    .SERDES_MODE("SLAVE"), .TRISTATE_WIDTH(1)
  ) u_s (
    .OQ(), .OFB(), .TQ(), .TFB(), .TBYTEOUT(), .SHIFTOUT1(s1), .SHIFTOUT2(s2),
    .CLK(sclk), .CLKDIV(pclk), .RST(rst), .OCE(1'b1), .TCE(1'b0),
    .D1(1'b0), .D2(1'b0), .D3(d[8]), .D4(d[9]),
    .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0),
    .SHIFTIN1(1'b0), .SHIFTIN2(1'b0),
    .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .TBYTEIN(1'b0));

  OBUFDS u_buf (.I(q), .O(tx_p), .OB(tx_n));
endmodule
