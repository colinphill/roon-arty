// 100 MHz processor clock to 74.25 MHz pixel and 371.25 MHz serial clocks.
// MMCM: 100 / 4 * 37.125 = 928.125 MHz, / 12.5 = 74.25 MHz exactly.
// PLL:  74.25 * 20 = 1485 MHz, / 4 = 371.25 MHz, / 20 = 74.25 MHz.
module clk_gen (
  input  logic clk100,
  input  logic rst,      // hold while clk100 may be stopped or changing
  output logic pclk,
  output logic sclk,     // 5x pclk, for DDR serialisers
  output logic locked
);
  logic mm_fb, mm_out, mm_buf, mm_lock;
  logic pl_fb, pl_p, pl_s;

  MMCME2_BASE #(
    .BANDWIDTH("LOW"), .CLKIN1_PERIOD(10.000), .DIVCLK_DIVIDE(4),
    .CLKFBOUT_MULT_F(37.125), .CLKOUT0_DIVIDE_F(12.500)
  ) u_mmcm (
    .CLKIN1(clk100), .CLKFBIN(mm_fb), .CLKFBOUT(mm_fb), .CLKFBOUTB(),
    .CLKOUT0(mm_out), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
    .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .LOCKED(mm_lock), .PWRDWN(1'b0), .RST(rst));

  BUFG u_buf_mm (.I(mm_out), .O(mm_buf));

  PLLE2_BASE #(
    .BANDWIDTH("HIGH"), .CLKIN1_PERIOD(13.468), .DIVCLK_DIVIDE(1),
    .CLKFBOUT_MULT(20), .CLKOUT0_DIVIDE(4), .CLKOUT1_DIVIDE(20)
  ) u_pll (
    .CLKIN1(mm_buf), .CLKFBIN(pl_fb), .CLKFBOUT(pl_fb),
    .CLKOUT0(pl_s), .CLKOUT1(pl_p), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
    .LOCKED(locked), .PWRDWN(1'b0), .RST(!mm_lock));

  BUFG u_buf_s (.I(pl_s), .O(sclk));
  BUFG u_buf_p (.I(pl_p), .O(pclk));
endmodule
