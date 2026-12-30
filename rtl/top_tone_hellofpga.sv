// The tone test on the HelloFPGA board.
//   KEY1       next format (0 to 7; there are too few LEDs to show the number)
//   KEY2 held  one channel at a time, two seconds each
//   LED1 clocks locked       LED2 receiver detected
module top_tone_hellofpga (
  input  logic       key1_n, key2_n,
  input  logic       hdmi_tx_hpd,
  output logic [1:0] led,
  output logic       hdmi_tx_clk_p, hdmi_tx_clk_n,
  output logic [2:0] hdmi_tx_d_p, hdmi_tx_d_n
);
  top_tone u_tone (
    .btn0(~key1_n), .sw0(~key2_n), .hdmi_tx_hpdn(~hdmi_tx_hpd),
    .led(), .led4_g(led[0]), .led5_b(led[1]),
    .hdmi_tx_clk_p, .hdmi_tx_clk_n, .hdmi_tx_d_p, .hdmi_tx_d_n);
endmodule
