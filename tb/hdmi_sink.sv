// Independent HDMI receiver model. Finds every period from the character
// stream alone, checks the rules a real receiver depends on, and queues the
// packets it decodes.
module hdmi_sink
  import hdmi_codes_pkg::*;
#(
  parameter bit CHECK_PIXELS = 0     // expect R = x, G = y, B = x ^ y (low 8 bits)
) (
  input logic            clk,
  input logic            en,
  input logic [2:0][9:0] tmds
);
  rx_pkt_t pkts [$];
  int     errors    = 0;
  longint now       = 0;
  int     n_islands = 0, n_lines = 0, max_island = 0, n_frames = 0;
  logic [23:0] last_pixel;
  logic        pix_ev = 0;         // toggles for every pixel, once the raster is known
  int          pix_col, pix_row;

  function void err(string s);
    errors++;
    if (errors < 30) $display("SINK ERROR @%0d: %s", now, s);
  endfunction

  // Divide the received codeword by x^8 + x^7 + x^6 + 1. Remainder must be 0.
  function automatic logic [7:0] remainder(input logic [63:0] cw, input int len);
    logic [8:0] r = '0;
    for (int i = 0; i < len; i++) begin
      r = {r[7:0], cw[i]};
      if (r[8]) r ^= 9'h1C1;
    end
    return r[7:0];
  endfunction

  function automatic logic [7:0] pix_dec(input logic [9:0] q);
    logic [7:0] d, o;
    d    = q[9] ? ~q[7:0] : q[7:0];
    o[0] = d[0];
    for (int i = 1; i < 8; i++) o[i] = q[8] ? d[i] ^ d[i-1] : ~(d[i] ^ d[i-1]);
    return o;
  endfunction

  typedef enum {CTRL, VGB, VIDEO, IGB, ISLAND, TGB} st_e;
  st_e  st = CTRL;
  int   cnt = 0, pre_v = 0, pre_d = 0, ctrl_len = 0, npk = 0, vis = 0;
  int   disp [3];
  logic hs = 0, vs = 0, hs_q = 0, vs_q = 0;
  logic synced = 0;
  longint last_ext = 0, hs_t = 0, vs_t = 0;
  logic [63:0] blk [4];
  logic [31:0] hdr;

  task automatic finish_packet();
    rx_pkt_t p;
    for (int i = 0; i < 4; i++)
      if (remainder(blk[i], 64) != 0) err($sformatf("subpacket %0d ECC", i));
    if (remainder({32'd0, hdr}, 32) != 0) err("header ECC");
    for (int i = 0; i < 3; i++) p.hb[i] = hdr[8*i +: 8];
    for (int i = 0; i < 28; i++) p.pb[i] = blk[i/7][8*(i%7) +: 8];
    p.t = now;
    pkts.push_back(p);
  endtask

  always @(posedge clk) if (en) begin : rx
    logic [2:0] c0, c1, c2;
    logic [4:0] t0, t1, t2;
    logic       is_ctl;
    now++;
    c0 = ctl_dec(tmds[0]); c1 = ctl_dec(tmds[1]); c2 = ctl_dec(tmds[2]);
    t0 = terc4_dec(tmds[0]); t1 = terc4_dec(tmds[1]); t2 = terc4_dec(tmds[2]);
    is_ctl = c0[2] && c1[2] && c2[2];

    case (st)
      CTRL: begin
        if (is_ctl) begin
          ctrl_len++;
          {vs, hs} = c0[1:0];
          pre_v = (c1[1:0] == 2'b01 && c2[1:0] == 2'b00) ? pre_v + 1 : 0;
          pre_d = (c1[1:0] == 2'b01 && c2[1:0] == 2'b01) ? pre_d + 1 : 0;
          if (ctrl_len > 40) synced = 1;
          if (ctrl_len == 32) begin
            if (last_ext != 0 && now - last_ext > 3712500) err("extended control period gap > 50 ms");
            last_ext = now;
          end
        end else if (synced) begin
          if (ctrl_len < 12) err($sformatf("control period only %0d long", ctrl_len));
          cnt = 1;
          if (pre_v == 8) begin
            if (tmds[0] != 10'b1011001100 || tmds[1] != 10'b0100110011 || tmds[2] != 10'b1011001100)
              err("bad video guard band");
            st = VGB;
          end else if (pre_d == 8) begin
            if (!t0[4] || t0[3:2] != 2'b11 || tmds[1] != 10'b0100110011 || tmds[2] != 10'b0100110011)
              err("bad island leading guard band");
            {vs, hs} = t0[1:0];
            st = IGB;
          end else begin
            err($sformatf("no preamble (v=%0d d=%0d)", pre_v, pre_d));
            ctrl_len = 0;
          end
        end
      end
      VGB: begin
        if (tmds[0] != 10'b1011001100 || tmds[1] != 10'b0100110011) err("video guard band length");
        st = VIDEO; cnt = 0; disp = '{0, 0, 0};
      end
      VIDEO: begin
        if (is_ctl) begin
          if (cnt != 1280) err($sformatf("line has %0d pixels", cnt));
          n_lines++; vis++;
          st = CTRL; ctrl_len = 1; pre_v = 0; pre_d = 0;
          {vs, hs} = c0[1:0];
        end else begin
          cnt++;
          last_pixel = {pix_dec(tmds[2]), pix_dec(tmds[1]), pix_dec(tmds[0])};
          if (vs_t != 0) begin pix_col = cnt - 1; pix_row = vis; pix_ev = ~pix_ev; end
          if (CHECK_PIXELS && vs_t != 0 &&
              last_pixel != {8'(cnt-1), 8'(vis), 8'(cnt-1) ^ 8'(vis)}) err("pixel value");
          for (int i = 0; i < 3; i++) begin
            disp[i] += 2*$countones(tmds[i]) - 10;
            if (disp[i] > 12 || disp[i] < -12) err("video DC balance");
          end
        end
      end
      IGB: begin
        if (!t0[4] || t0[3:2] != 2'b11 || tmds[1] != 10'b0100110011) err("island guard band length");
        st = ISLAND; cnt = 0; npk = 0; n_islands++;
      end
      ISLAND: begin
        if (cnt == 0 && npk > 0 && tmds[1] == 10'b0100110011 && tmds[2] == 10'b0100110011) begin
          if (!t0[4] || t0[3:2] != 2'b11) err("bad island trailing guard band");
          {vs, hs} = t0[1:0];
          if (npk > max_island) max_island = npk;
          if (npk > 18) err("more than 18 packets in an island");
          st = TGB;
        end else begin
          if (!t0[4] || !t1[4] || !t2[4]) err("non-TERC4 character in island");
          {vs, hs} = t0[1:0];
          if (t0[3] != !(npk == 0 && cnt == 0)) err("channel 0 D3");
          hdr[cnt] = t0[2];
          for (int i = 0; i < 4; i++) begin
            blk[i][2*cnt]   = t1[i];
            blk[i][2*cnt+1] = t2[i];
          end
          cnt++;
          if (cnt == 32) begin
            finish_packet();
            cnt = 0; npk++;
          end
        end
      end
      TGB: begin
        if (tmds[1] != 10'b0100110011 || tmds[2] != 10'b0100110011) err("trailing guard length");
        st = CTRL; ctrl_len = 0; pre_v = 0; pre_d = 0;
      end
    endcase

    // CEA-861 timing for 720p60
    if (hs && !hs_q) begin
      if (hs_t != 0 && now - hs_t != 1650) err($sformatf("line length %0d", now - hs_t));
      hs_t = now;
    end
    if (!hs && hs_q && hs_t != 0 && now - hs_t != 40) err("hsync width");
    if (vs && !vs_q) begin
      if (vs_t != 0) begin
        n_frames++;
        if (now - vs_t != 1650*750) err($sformatf("frame length %0d", now - vs_t));
        if (vis != 720) err($sformatf("%0d active lines", vis));
      end
      if (!(hs && !hs_q)) err("vsync not aligned to hsync");
      vs_t = now; vis = 0;
    end
    if (!vs && vs_q && vs_t != 0 && now - vs_t != 5*1650) err("vsync width");
    hs_q = hs; vs_q = vs;
  end
endmodule
