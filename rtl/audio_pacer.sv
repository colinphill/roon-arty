// Derives the audio packet rate and the clock regeneration cadence directly
// from the pixel clock, so N and CTS are exact and never need measuring.
//
// The receiver rebuilds fs = f_pixel * N / (128 * CTS). Therefore:
//   PCM: one frame per packet       -> tick rate fs           -> modulus 128*CTS
//   DSD: 28 bits/channel per packet -> tick rate 64*fs/28     -> modulus  56*CTS
module audio_pacer (
  input  logic        clk,
  input  logic        en,        // accumulators are held at zero while low
  input  logic [19:0] n,
  input  logic [19:0] cts,
  input  logic [23:0] modulus,
  output logic        tick,      // time to build one audio packet
  output logic        acr_tick   // time to send one clock regeneration packet
);
  logic [23:0] acc;
  logic [24:0] sum;
  logic [19:0] acr_cnt;

  assign sum = {1'b0, acc} + 25'(n);

  always_ff @(posedge clk) begin
    if (!en) begin
      acc      <= '0;
      acr_cnt  <= '0;
      tick     <= 1'b0;
      acr_tick <= 1'b0;
    end else begin
      tick     <= (sum >= {1'b0, modulus});
      acc      <= (sum >= {1'b0, modulus}) ? 24'(sum - modulus) : sum[23:0];
      acr_tick <= (acr_cnt == 0);
      acr_cnt  <= (acr_cnt == cts - 1'b1) ? '0 : acr_cnt + 1'b1;
    end
  end
endmodule
