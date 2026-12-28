// Turns the interleaved 32-bit word stream into one value per HDMI slot per
// tick: a 24-bit PCM sample, or the next 28 bits of DSD.
//
// PCM words are S32_LE, of which the top 24 bits are used. DSD words are
// DSD_U32_BE: the byte at the lowest address is first in time, MSB first.
// Seven 32-bit DSD frames become eight 28-bit packets, so no bit is lost.
module audio_framer
  import hdmi_pkg::*;
(
  input  logic              clk,
  input  logic              en,         // low clears all stream state
  input  logic              flush,      // drop buffered source data, keep packets going
  input  logic              running,    // source is expected to deliver data
  input  audio_cfg_t        cfg,

  input  logic              s_valid,
  input  logic [31:0]       s_data,
  output logic              s_ready,

  input  logic              tick,
  output logic              out_valid,
  output logic [7:0][27:0]  out_slot,   // PCM in [23:0], DSD in [27:0], MSB first
  output logic              underrun    // pulse: a tick found no data
);
  localparam logic [27:0] DSD_IDLE = 28'h6969696;

  function automatic logic [31:0] bswap(input logic [31:0] w);
    return {w[7:0], w[15:8], w[23:16], w[31:24]};
  endfunction

  // Collect one source frame ahead of time.
  logic [7:0][31:0] frame;
  logic [3:0]       fill;
  logic             full, take;

  assign full    = (fill == cfg.nch);
  assign s_ready = en && !flush && !full;

  always_ff @(posedge clk) begin
    if (!en || flush) fill <= '0;
    else if (take) fill <= '0;
    else if (s_valid && s_ready) fill <= fill + 1'b1;
    if (s_valid && s_ready)
      frame[fill[2:0]] <= cfg.dsd ? bswap(s_data) : s_data;
  end

  // DSD 32-to-28 gearbox. res holds the 4*phase bits left over, left aligned.
  logic [7:0][27:0] res;
  logic [2:0]       phase;
  logic [7:0][59:0] joined;
  logic [19:0]      preroll;
  logic             started, need, play;

  for (genvar c = 0; c < 8; c++) begin : g_join
    assign joined[c] = {res[c], 32'd0} | ({frame[c], 28'd0} >> {phase, 2'b00});
  end

  assign need = !(cfg.dsd && phase == 3'd7);
  assign play = tick && (preroll == 0) && !flush && (full || !need);
  assign take = play && need;

  always_ff @(posedge clk) begin
    out_valid <= tick && en;
    underrun  <= tick && en && running && started && (preroll == 0) && need && !full;
    if (!en) begin
      phase   <= '0;
      res     <= '0;
      preroll <= cfg.preroll;
      started <= 1'b0;
    end else begin
      if (tick && preroll != 0) preroll <= preroll - 1'b1;
      if (!running)  started <= 1'b0;
      else if (take) started <= 1'b1;
      if (flush) begin
        phase   <= '0;
        res     <= '0;
        started <= 1'b0;
      end else if (play && cfg.dsd) begin
        phase <= phase + 1'b1;
        for (int c = 0; c < 8; c++)
          res[c] <= need ? joined[c][31:4] : '0;
      end
    end
    if (tick) begin
      for (int s = 0; s < 8; s++) begin
        if (cfg.slot_map[s][3] || !play)
          out_slot[s] <= cfg.dsd ? DSD_IDLE : '0;
        else if (cfg.dsd)
          out_slot[s] <= need ? joined[cfg.slot_map[s][2:0]][59:32]
                              : res[cfg.slot_map[s][2:0]];
        else
          out_slot[s] <= {4'd0, frame[cfg.slot_map[s][2:0]][31:8]};
      end
    end
  end
endmodule
