// Stand-alone test image for the Arty Z7: no software, but the processor must have been set up
// (by U-Boot or over JTAG) because it supplies the clock.
//   BTN0       next format (the four LEDs show the number, 0 to 7)
//   SW0 up     one channel at a time, two seconds each; down: all channels
//   LED4 green clocks locked       LED5 blue  receiver detected
module top_tone
  import hdmi_pkg::*;
(
  input  logic       btn0,
  input  logic       sw0,
  input  logic       hdmi_tx_hpdn,
  output logic [3:0] led,
  output logic       led4_g,
  output logic       led5_b,
  output logic       hdmi_tx_clk_p, hdmi_tx_clk_n,
  output logic [2:0] hdmi_tx_d_p, hdmi_tx_d_n
);
  logic clk100, rst_n;
  ps_clk u_ps (.clk100, .rst_n);

  logic pclk, prst, locked;
  logic [2:0][9:0] tmds;
  hdmi_phy u_phy (
    .clk100, .rst_n, .pclk, .prst, .locked, .tmds,
    .hdmi_clk_p(hdmi_tx_clk_p), .hdmi_clk_n(hdmi_tx_clk_n),
    .hdmi_d_p(hdmi_tx_d_p), .hdmi_d_n(hdmi_tx_d_n));

  // Format table
  function automatic audio_cfg_t fmt(input logic dsd, input int ch, input int fs);
    audio_cfg_t c;
    logic       f48;
    int         m;
    f48        = (fs % 48000) == 0;
    m          = fs / (f48 ? 48000 : 44100);
    c.preroll  = 20'd0;
    c.n        = 20'((f48 ? 6144 : 6272) * m);
    c.cts      = f48 ? 20'd74250 : 20'd82500;
    c.modulus  = 24'((f48 ? 74250 : 82500) * (dsd ? 56 : 128));
    c.dsd      = dsd;
    c.layout   = (ch != 2);
    c.nch      = 4'(ch);
    c.cc       = 3'(ch - 1);
    c.sf       = dsd ? 3'd2 : 3'd0;
    c.sp       = (ch == 2) ? 4'b0001 : (ch == 6) ? 4'b0111 : 4'b1111;
    c.ca       = (ch == 2) ? 8'h00   : (ch == 6) ? 8'h0B   : 8'h13;
    // tone channel order FL FR RL RR FC LFE SL SR, as ALSA delivers it
    c.slot_map = (ch == 2) ? 32'h8888_8810 : (ch == 6) ? 32'h8832_4510 : 32'h3276_4510;
    unique case (fs)
      44100:   c.cs_freq = 4'b0000;
      48000:   c.cs_freq = 4'b0010;
      88200:   c.cs_freq = 4'b1000;
      96000:   c.cs_freq = 4'b1010;
      176400:  c.cs_freq = 4'b1100;
      default: c.cs_freq = 4'b1110;
    endcase
    return c;
  endfunction
  localparam audio_cfg_t FMT [8] = '{
    fmt(1'b0, 2,  48000),   // 0
    fmt(1'b0, 2,  44100),   // 1
    fmt(1'b0, 2, 192000),   // 2
    fmt(1'b0, 6,  96000),   // 3
    fmt(1'b0, 8,  48000),   // 4
    fmt(1'b0, 8, 192000),   // 5
    fmt(1'b1, 2,  44100),   // 6: DSD64 stereo
    fmt(1'b1, 6,  44100)};  // 7: DSD64 5.1

  // Button debounce and a short audio-off gap around each change
  logic        btn_s, sw_s, btn_ok, btn_ok_q;
  logic [19:0] deb;
  logic [2:0]  sel;
  logic [21:0] gap;
  logic        audio_en;
  audio_cfg_t  cfg;
  cdc_sync u_s_btn (.clk(pclk), .d(btn0), .q(btn_s));
  cdc_sync u_s_sw  (.clk(pclk), .d(sw0),  .q(sw_s));
  assign audio_en = &gap;
  always_ff @(posedge pclk) begin
    if (prst) begin
      deb      <= '0;
      btn_ok   <= 1'b0;
      btn_ok_q <= 1'b0;
      sel      <= '0;
      gap      <= '0;
    end else begin
      deb      <= (btn_s == btn_ok) ? '0 : deb + 1'b1;
      if (&deb) btn_ok <= btn_s;
      btn_ok_q <= btn_ok;
      if (btn_ok && !btn_ok_q) begin
        sel <= sel + 1'b1;
        gap <= '0;
      end else if (!audio_en) begin
        gap <= gap + 1'b1;
      end
    end
    cfg <= FMT[sel];
  end

  // Channel stepping
  logic [27:0] sec2;
  logic [2:0]  solo;
  always_ff @(posedge pclk) begin
    if (!audio_en) begin
      sec2 <= '0;
      solo <= '0;
    end else if (sec2 == 28'd148_499_999) begin
      sec2 <= '0;
      solo <= (4'(solo) + 1'b1 == cfg.nch) ? '0 : solo + 1'b1;
    end else begin
      sec2 <= sec2 + 1'b1;
    end
  end

  logic        s_valid, s_ready;
  logic [31:0] s_data;
  tone_gen u_tone (
    .clk(pclk), .en(audio_en), .dsd(cfg.dsd), .nch(cfg.nch),
    .ch_on(sw_s ? 8'd1 << solo : 8'hFF),
    .rate_shift(cfg.dsd ? 2'd1 : cfg.n > 20'd12544 ? 2'd2 : cfg.n > 20'd6272 ? 2'd1 : 2'd0),
    .m_valid(s_valid), .m_data(s_data), .m_ready(s_ready));

  // Eight colour bars (limited range), so the picture shows at a glance that red, green and
  // blue are on the right lanes: white yellow cyan green magenta red blue black
  logic [10:0] x;
  logic [23:0] rgb;
  logic [2:0]  bar;
  assign bar = 3'(x / 11'd160);
  always_ff @(posedge pclk) rgb <= {bar[1] ? 8'd16 : 8'd235, bar[2] ? 8'd16 : 8'd235, bar[0] ? 8'd16 : 8'd235};

  hdmi_tx u_tx (
    .clk(pclk), .rst(prst), .cfg, .audio_en, .flush(1'b0), .running(1'b1),
    .s_valid, .s_data, .s_ready, .underrun(), .overflow(),
    .pix_x(x), .pix_y(), .frame_start(), .pix_rgb(rgb), .tmds);

  assign led    = {1'b0, sel};
  assign led4_g = locked;
  assign led5_b = ~hdmi_tx_hpdn;
endmodule
