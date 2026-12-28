// Shared types and constants for the HDMI transmitter.
// Section and table numbers refer to the HDMI Specification 1.3a.
package hdmi_pkg;

  // CEA-861 video code 4: 1280x720p60, 74.25 MHz pixel clock, positive syncs.
  localparam int H_ACTIVE = 1280;
  localparam int H_FRONT  = 110;
  localparam int H_SYNC   = 40;
  localparam int H_BACK   = 220;
  localparam int H_TOTAL  = H_ACTIVE + H_FRONT + H_SYNC + H_BACK;  // 1650
  localparam int V_ACTIVE = 720;
  localparam int V_FRONT  = 5;
  localparam int V_SYNC   = 5;
  localparam int V_BACK   = 20;
  localparam int V_TOTAL  = V_ACTIVE + V_FRONT + V_SYNC + V_BACK;  // 750

  // What a TMDS channel is sending in a given pixel period.
  typedef enum logic [2:0] {
    P_CTRL,      // control characters (blanking, preambles)
    P_VIDEO,     // 8b/10b pixel data
    P_VGUARD,    // video leading guard band   (Table 5-5)
    P_TERC4,     // data island payload        (5.4.3)
    P_DGUARD     // data island guard band     (Table 5-6)
  } period_e;

  // One data island packet: 3 header bytes and 4 subpackets of 7 bytes.
  // hb[7:0] is HB0. sb[i][7:0] is SB0 of subpacket i.
  typedef struct packed {
    logic [3:0][55:0] sb;
    logic [23:0]      hb;
  } packet_t;

  // Stream format. Written while audio is disabled, then held static.
  typedef struct packed {
    logic [19:0]     preroll;    // silent packets to send before consuming data
    logic [23:0]     modulus;    // pacing modulus: PCM 128*CTS, DSD 56*CTS
    logic [19:0]     cts;
    logic [19:0]     n;
    logic [7:0][3:0] slot_map;   // HDMI slot -> source channel; bit 3 set = silent
    logic [7:0]      ca;         // Audio InfoFrame speaker allocation
    logic [3:0]      cs_freq;    // IEC 60958 channel status bits 27:24
    logic [2:0]      sf;         // Audio InfoFrame sample frequency (DSD only)
    logic [2:0]      cc;         // Audio InfoFrame channel count minus 1
    logic [3:0]      nch;        // interleaved 32-bit words per source frame
    logic [3:0]      sp;         // subpackets present
    logic            layout;     // 0: 2 channels, 1: up to 8 channels
    logic            dsd;        // 1: One Bit Audio, 0: L-PCM
  } audio_cfg_t;

  // One CRC step of G(x) = 1 + x^6 + x^7 + x^8, data LSB first (5.2.3.5).
  function automatic logic [7:0] ecc_step(input logic [7:0] ecc, input logic d);
    return (ecc >> 1) ^ ((ecc[0] ^ d) ? 8'h83 : 8'h00);
  endfunction

  // InfoFrame packet with its checksum. pb holds data bytes 1..13.
  function automatic packet_t infoframe(input logic [7:0]        hb0, hb1, hb2,
                                        input logic [12:0][7:0]  pb);
    packet_t          p;
    logic [27:0][7:0] body;
    logic [7:0]       sum;
    sum  = hb0 + hb1 + hb2;
    body = '0;
    for (int i = 0; i < 13; i++) begin
      sum       = sum + pb[i];
      body[i+1] = pb[i];
    end
    body[0] = 8'd0 - sum;
    p.hb    = {hb2, hb1, hb0};
    p.sb    = body;
    return p;
  endfunction

  // AVI InfoFrame: RGB full range, 16:9, underscan, IT content, VIC 4.
  function automatic packet_t avi_infoframe();
    logic [12:0][7:0] pb;
    pb    = '0;
    pb[0] = 8'h12;   // RGB, active format info valid, underscanned
    pb[1] = 8'h28;   // 16:9, active format same as picture
    pb[2] = 8'h84;   // IT content, limited range RGB (6.6 requires it at 720p)
    pb[3] = 8'd4;    // VIC 4
    return infoframe(8'h82, 8'h02, 8'd13, pb);
  endfunction

  function automatic packet_t audio_infoframe(input audio_cfg_t c);
    logic [12:0][7:0] pb;
    pb    = '0;
    pb[0] = {5'd0, c.cc};
    pb[1] = {3'd0, c.dsd ? c.sf : 3'd0, 2'd0};
    pb[3] = c.ca;
    return infoframe(8'h84, 8'h01, 8'd10, pb);
  endfunction

  function automatic packet_t acr_packet(input logic [19:0] n, input logic [19:0] cts);
    packet_t     p;
    logic [55:0] s;
    s    = {n[7:0], n[15:8], 4'd0, n[19:16], cts[7:0], cts[15:8], 4'd0, cts[19:16], 8'd0};
    p.hb = 24'h000001;
    p.sb = {4{s}};
    return p;
  endfunction

endpackage
