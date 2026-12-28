// Queues audio packets and picks the next packet for the scheduler.
// Priority: clock regeneration, Audio InfoFrame, AVI InfoFrame, audio samples.
// The Audio InfoFrame therefore always precedes the first sample of a stream,
// which 8.2.2 requires for One Bit Audio.
module packet_source
  import hdmi_pkg::*;
#(
  parameter int AW = 4
) (
  input  logic       clk,
  input  logic       rst,
  input  logic       audio_en,
  input  audio_cfg_t cfg,
  input  logic       frame_start,
  input  logic       acr_tick,
  input  logic       smp_valid,
  input  packet_t    smp_pkt,
  output logic       overflow,

  output logic       pkt_valid,
  output packet_t    pkt,
  input  logic       pkt_take
);
  (* ram_style = "distributed" *) packet_t mem [2**AW];
  logic [AW:0] wp, rp;
  logic        empty, full, load, pop;
  logic        audio_en_q, acr_req, aif_req, avi_req;

  assign empty = (wp == rp);
  assign full  = (wp[AW-1:0] == rp[AW-1:0]) && (wp[AW] != rp[AW]);
  assign load  = !pkt_valid || pkt_take;
  assign pop   = load && !acr_req && !aif_req && !avi_req && !empty;

  always_ff @(posedge clk) if (smp_valid && !full) mem[wp[AW-1:0]] <= smp_pkt;

  always_ff @(posedge clk) begin
    if (rst || !audio_en) begin
      wp       <= '0;
      rp       <= '0;
      overflow <= 1'b0;
    end else begin
      wp       <= wp + (AW+1)'(smp_valid && !full);
      rp       <= rp + (AW+1)'(pop);
      overflow <= smp_valid && full;
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      audio_en_q <= 1'b0;
      acr_req    <= 1'b0;
      aif_req    <= 1'b0;
      avi_req    <= 1'b0;
      pkt_valid  <= 1'b0;
      pkt        <= '0;
    end else begin
      audio_en_q <= audio_en;
      if (load) begin
        pkt_valid <= acr_req || aif_req || avi_req || !empty;
        if (acr_req) begin
          pkt     <= acr_packet(cfg.n, cfg.cts);
          acr_req <= 1'b0;
        end else if (aif_req) begin
          pkt     <= audio_infoframe(cfg);
          aif_req <= 1'b0;
        end else if (avi_req) begin
          pkt     <= avi_infoframe();
          avi_req <= 1'b0;
        end else begin
          pkt <= mem[rp[AW-1:0]];
        end
      end
      // New requests win over the clears above
      if (frame_start) avi_req <= 1'b1;
      if (audio_en && (frame_start || !audio_en_q)) aif_req <= 1'b1;
      if (acr_tick) acr_req <= 1'b1;
      if (!audio_en) begin
        acr_req <= 1'b0;
        aif_req <= 1'b0;
      end
    end
  end
endmodule
