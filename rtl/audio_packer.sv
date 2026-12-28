// Builds Audio Sample Packets (5.3.4) or One Bit Audio Sample Packets (5.3.9).
// One sample period per packet in both layouts.
module audio_packer
  import hdmi_pkg::*;
(
  input  logic             clk,
  input  logic             en,
  input  audio_cfg_t       cfg,
  input  logic             in_valid,
  input  logic [7:0][27:0] in_slot,
  output logic             out_valid,
  output packet_t          out_pkt
);
  logic [7:0] frame_cnt;   // position in the 192-frame channel status block

  // Consumer channel status: L-PCM, no copyright asserted, 24-bit words.
  function automatic logic cs_bit(input logic [7:0] n, input logic [3:0] chan,
                                  input logic [3:0] freq);
    logic [39:0] cs;
    cs        = '0;
    cs[2]     = 1'b1;
    cs[23:20] = chan;
    cs[27:24] = freq;
    cs[35:32] = 4'b1011;
    return (n < 40) ? cs[n[5:0]] : 1'b0;
  endfunction

  logic [7:0]       c;
  logic [3:0][55:0] pcm_sb, dsd_sb;
  always_comb begin
    for (int s = 0; s < 8; s++)
      c[s] = cs_bit(frame_cnt, 4'(s + 1), cfg.cs_freq);
    for (int i = 0; i < 4; i++) begin
      logic pl, pr;
      pl = ^in_slot[2*i][23:0]   ^ c[2*i];
      pr = ^in_slot[2*i+1][23:0] ^ c[2*i+1];
      // SB6: PR CR UR VR PL CL UL VL. V = 0 marks the sample valid.
      pcm_sb[i] = {pr, c[2*i+1], 2'b00, pl, c[2*i], 2'b00,
                   in_slot[2*i+1][23:0], in_slot[2*i][23:0]};
      dsd_sb[i] = {in_slot[2*i+1][27:24], in_slot[2*i][27:24],
                   in_slot[2*i+1][23:0], in_slot[2*i][23:0]};
    end
  end

  always_ff @(posedge clk) begin
    out_valid <= in_valid && en;
    if (!en)
      frame_cnt <= '0;
    else if (in_valid)
      frame_cnt <= (frame_cnt == 191) ? '0 : frame_cnt + 1'b1;

    out_pkt.hb[7:0]   <= cfg.dsd ? 8'h07 : 8'h02;
    out_pkt.hb[15:8]  <= {3'd0, cfg.layout, cfg.sp};
    out_pkt.hb[23:16] <= (!cfg.dsd && frame_cnt == 0) ? {cfg.sp, 4'd0} : 8'd0;
    for (int i = 0; i < 4; i++)
      out_pkt.sb[i] <= !cfg.sp[i] ? '0 : cfg.dsd ? dsd_sb[i] : pcm_sb[i];
  end
endmodule
