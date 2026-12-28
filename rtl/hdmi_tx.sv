// Complete HDMI transmitter in the pixel clock domain, up to the 10-bit TMDS
// words. Audio arrives as interleaved 32-bit words.
module hdmi_tx
  import hdmi_pkg::*;
(
  input  logic            clk,
  input  logic            rst,

  // cfg must be stable from before audio_en rises until after it falls
  input  audio_cfg_t      cfg,
  input  logic            audio_en,
  input  logic            flush,
  input  logic            running,
  input  logic            s_valid,
  input  logic [31:0]     s_data,
  output logic            s_ready,
  output logic            underrun,
  output logic            overflow,

  // Picture: supply pix_rgb exactly one clock after pix_x / pix_y
  output logic [10:0]     pix_x,
  output logic [9:0]      pix_y,
  output logic            frame_start,
  input  logic [23:0]     pix_rgb,      // {R, G, B}

  output logic [2:0][9:0] tmds
);
  logic de, hsync, vsync;
  video_timing u_timing (
    .clk, .rst, .x(pix_x), .y(pix_y), .de, .hsync, .vsync, .frame_start);

  // Local copy of the configuration, taken while audio is off.
  audio_cfg_t c;
  logic       en;
  always_ff @(posedge clk) begin
    if (rst) en <= 1'b0;
    else     en <= audio_en;
    if (!en) c <= cfg;
  end

  logic             tick, acr_tick;
  logic             fr_valid, smp_valid;
  logic [7:0][27:0] fr_slot;
  packet_t          smp_pkt, pkt;
  logic             pkt_valid, pkt_take;

  audio_pacer u_pacer (
    .clk, .en, .n(c.n), .cts(c.cts), .modulus(c.modulus), .tick, .acr_tick);

  audio_framer u_framer (
    .clk, .en, .flush, .running, .cfg(c), .s_valid, .s_data, .s_ready,
    .tick, .out_valid(fr_valid), .out_slot(fr_slot), .underrun);

  audio_packer u_packer (
    .clk, .en, .cfg(c), .in_valid(fr_valid), .in_slot(fr_slot),
    .out_valid(smp_valid), .out_pkt(smp_pkt));

  packet_source u_source (
    .clk, .rst, .audio_en(en), .cfg(c), .frame_start, .acr_tick,
    .smp_valid, .smp_pkt, .overflow, .pkt_valid, .pkt, .pkt_take);

  period_e         period;
  logic [2:0][1:0] ctrl;
  logic [2:0][3:0] nibble;
  packet_scheduler u_sched (
    .clk, .rst, .x(pix_x), .y(pix_y), .de, .hsync, .vsync,
    .pkt_valid, .pkt, .pkt_take, .period, .ctrl, .nibble);

  for (genvar i = 0; i < 3; i++) begin : g_enc   // 0: blue, 1: green, 2: red
    tmds_encoder #(.CHANNEL(i)) u_enc (
      .clk, .rst, .period, .video(pix_rgb[8*i +: 8]),
      .ctrl(ctrl[i]), .nibble(nibble[i]), .tmds(tmds[i]));
  end
endmodule
