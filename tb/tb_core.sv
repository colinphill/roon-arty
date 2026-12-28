// System test of roon_hdmi_core: registers and DMA on one side, an independent
// HDMI receiver on the other. Buffer contents are random and every received
// audio bit is compared with memory.
`timescale 1ns/1ps
module tb_core;
  import hdmi_codes_pkg::*;
  localparam int BUF = 12*1024;       // small, so it wraps; multiple of 384 = lcm(128, 24)
  localparam int PER = 3072;
  localparam logic [31:0] BASE = 32'h1000_0000;

  logic aclk = 0, pclk = 0, arst = 1, prst = 1;
  always #5ns    aclk = ~aclk;
  always #6.734ns pclk = ~pclk;

  // AXI
  logic        awv=0, awr, wv=0, wr, bv, arv=0, arr, rv, rl;
  logic [31:0] awa=0, wd=0, ara=0, rd;
  logic        mv, mr=0, mrv=0, mrr, mrl=0;
  logic [31:0] ma;
  logic [3:0]  ml;
  logic [63:0] md=0;
  logic        irq, hpd=0;
  logic [2:0][9:0] tmds;
  logic [10:0] px; logic [9:0] py;
  logic [23:0] rgb;
  logic        pf;

  roon_hdmi_core dut (
    .aclk, .arst,
    .s_awvalid(awv), .s_awready(awr), .s_awaddr(awa), .s_awid(12'h5A), .s_wvalid(wv), .s_wready(wr),
    .s_wdata(wd), .s_wstrb(4'hF), .s_wlast(1'b1), .s_bvalid(bv), .s_bready(1'b1), .s_bid(),
    .s_arvalid(arv), .s_arready(arr), .s_araddr(ara), .s_arid(12'h3), .s_arlen(4'd0),
    .s_rvalid(rv), .s_rready(1'b1), .s_rdata(rd), .s_rid(), .s_rlast(rl),
    .m_arvalid(mv), .m_arready(mr), .m_araddr(ma), .m_arlen(ml), .m_rvalid(mrv), .m_rready(mrr),
    .m_rdata(md), .m_rresp(2'b00), .m_rlast(mrl),
    .irq, .hpd_async(hpd), .pclk, .prst, .locked(!prst),
    .pix_x(px), .pix_y(py), .pix_frame(pf), .pix_rgb(rgb), .tmds);

  hdmi_sink sink (.clk(pclk), .en(!prst), .tmds);

  // The screen runs throughout, so every audio test also covers it
  screen_rig screen (.aclk, .arst, .pclk, .prst, .px, .py, .pf, .rgb);
  int pixels = 0;
  always @(sink.pix_ev) if (screen.checking) begin
    pixels++;
    if (sink.last_pixel !== screen.expected(sink.pix_col, sink.pix_row))
      fail($sformatf("pixel %0d,%0d is %h", sink.pix_col, sink.pix_row, sink.last_pixel));
  end

  int errors = 0;
  function void fail(string s);
    errors++;
    if (errors < 40) $display("ERROR %0t: %s", $time, s);
  endfunction

  // ---- Memory ----
  logic [7:0] mem [BUF];
  logic       stall = 0;
  int         bursts = 0;
  initial forever begin
    logic [31:0] a;
    @(posedge aclk);
    if (mv && !stall) begin
      repeat ($urandom_range(0, 12)) @(posedge aclk);
      mr <= 1; @(posedge aclk); a = ma; mr <= 0;
      if (a < BASE || a - BASE + 128 > BUF) fail($sformatf("read outside buffer %h", a));
      if (a[6:0] != 0 || ml != 15) fail("burst alignment");
      bursts++;
      repeat ($urandom_range(2, 30)) @(posedge aclk);
      for (int i = 0; i < 16; i++) begin
        for (int b = 0; b < 8; b++) md[8*b +: 8] <= mem[a - BASE + 8*i + b];
        mrv <= 1; mrl <= (i == 15);
        @(posedge aclk); while (!mrr) @(posedge aclk);
        mrv <= 0; mrl <= 0;
        if ($urandom_range(0, 3) == 0) @(posedge aclk);
      end
    end
  end

  task automatic wreg(input logic [7:0] a, input logic [31:0] d);
    @(posedge aclk); awv <= 1; awa <= 32'h43C0_0000 | a; wv <= 1; wd <= d;
    fork
      begin do @(posedge aclk); while (!awr); awv <= 0; end
      begin do @(posedge aclk); while (!wr);  wv  <= 0; end
    join
    while (!bv) @(posedge aclk);
    @(posedge aclk);
  endtask
  task automatic rreg(input logic [7:0] a, output logic [31:0] d);
    @(posedge aclk); arv <= 1; ara <= 32'h43C0_0000 | a;
    do @(posedge aclk); while (!arr); arv <= 0;
    while (!rv) @(posedge aclk);
    d = rd;
    @(posedge aclk);
  endtask

  // ---- Receiver-side checking ----
  typedef struct {bit dsd; int ch; int fs; int n; int cts; int mod_; int cc; int ca; int sf; int csf; int sp; int map[8];} fmt_t;
  fmt_t   f;
  bit     chk = 0, started;
  int     widx;                    // PCM: frame index; DSD: bit index per channel
  int     n_smp, n_aif, n_avi, n_acr, n_idle_after, csn;
  longint t_first, t_last;
  bit     seen_aif;
  logic [191:0] cs [8];

  function automatic logic src_bit(input int ch, input int bitpos);   // DSD, time order
    int fr = bitpos / 32, b = bitpos % 32;
    int a  = ((fr * f.ch + ch) * 4 + b/8) % BUF;
    return mem[a][7 - b%8];
  endfunction
  function automatic logic [23:0] src_pcm(input int ch, input int fr);
    int a = ((fr * f.ch + ch) * 4) % BUF;
    return {mem[a+3], mem[a+2], mem[a+1]};
  endfunction

  task automatic check_sum(input rx_pkt_t p);
    logic [7:0] s = p.hb[0] + p.hb[1] + p.hb[2];
    for (int i = 0; i <= p.hb[2]; i++) s += p.pb[i];
    if (s != 0) fail("InfoFrame checksum");
  endtask

  task automatic check_audio(input rx_pkt_t p);
    logic [27:0] got [8];
    logic        idle = 1, b;
    int          nsub = (f.ch == 2) ? 1 : 4;
    if (!seen_aif) fail("audio sample before Audio InfoFrame");
    if (p.hb[0] != (f.dsd ? 8'h07 : 8'h02)) begin fail($sformatf("packet type %h", p.hb[0])); return; end
    if (p.hb[1] != {3'd0, f.ch != 2, 4'(f.sp)}) fail($sformatf("HB1 %h", p.hb[1]));
    for (int s = 0; s < 4; s++) begin
      logic [55:0] sb;
      for (int k = 0; k < 7; k++) sb[8*k +: 8] = p.pb[7*s + k];
      if (f.dsd) begin
        got[2*s]   = {sb[51:48], sb[23:0]};
        got[2*s+1] = {sb[55:52], sb[47:24]};
      end else begin
        got[2*s]   = sb[23:0];
        got[2*s+1] = sb[47:24];
        if (f.sp[s]) begin
          if (^sb[23:0] ^ ^sb[51:48]) fail("left parity");
          if (^sb[47:24] ^ ^sb[55:52]) fail("right parity");
          if (sb[48] || sb[52]) fail("validity bit");
          if (p.hb[2][4+s]) begin
            if (n_smp > 0 && csn != 192) fail($sformatf("channel status block %0d", csn));
          end
        end
      end
    end
    if (!f.dsd) begin
      if (p.hb[2][7:4] != 0 && p.hb[2][7:4] != f.sp) fail("B bits");
      if (p.hb[2][4]) csn = 0;
      for (int s = 0; s < 4; s++) if (f.sp[s]) begin
        cs[2*s][csn]   = p.pb[7*s+6][2];
        cs[2*s+1][csn] = p.pb[7*s+6][6];
      end
      csn++;
      if (csn == 192)
        for (int s = 0; s < 8; s++) if (f.sp[s/2]) begin
          if (cs[s][27:24] != f.csf) fail($sformatf("channel status fs %h", cs[s][27:24]));
          if (cs[s][23:20] != s + 1 || cs[s][1:0] != 0 || cs[s][35:32] != 4'hB) fail("channel status fields");
        end
    end
    if (n_smp == 0) t_first = p.t;
    t_last = p.t;
    n_smp++;
    for (int s = 0; s < 8; s++)
      if (f.sp[s/2] && f.map[s] < 8 && got[s] != (f.dsd ? 28'h6969696 : 28'd0)) idle = 0;
    if (idle) begin
      if (started) n_idle_after++;
      return;
    end
    started = 1;
    for (int s = 0; s < 8; s++) if (f.sp[s/2]) begin
      logic [27:0] e;
      if (f.map[s] >= 8) e = f.dsd ? 28'h6969696 : 28'd0;
      else if (f.dsd) for (int k = 0; k < 28; k++) e[27-k] = src_bit(f.map[s], widx + k);
      else e = src_pcm(f.map[s], widx);
      if (got[s] !== e) fail($sformatf("slot %0d pos %0d got %h want %h", s, widx, got[s], e));
    end
    widx += f.dsd ? 28 : 1;
  endtask

  always @(posedge pclk) while (sink.pkts.size() > 0) begin
    automatic rx_pkt_t p = sink.pkts.pop_front();
    if (chk) case (p.hb[0])
      8'h00: ;
      8'h01: begin
        n_acr++;
        for (int s = 0; s < 4; s++) begin
          if ({p.pb[7*s+1][3:0], p.pb[7*s+2], p.pb[7*s+3]} != f.cts) fail("CTS");
          if ({p.pb[7*s+4][3:0], p.pb[7*s+5], p.pb[7*s+6]} != f.n) fail("N");
        end
      end
      8'h82: begin n_avi++; check_sum(p); if (p.pb[4] != 4) fail("VIC"); end
      8'h84: begin
        n_aif++; seen_aif = 1; check_sum(p);
        if (p.pb[1] != f.cc || p.pb[2] != (f.sf << 2) || p.pb[4] != f.ca) fail("Audio InfoFrame fields");
      end
      default: check_audio(p);
    endcase
  end

  task automatic setup(input bit dsd, input int ch, input int fs);
    bit is48 = (fs % 48000 == 0);
    int mult = fs / (is48 ? 48000 : 44100);
    f.dsd = dsd; f.ch = ch; f.fs = fs;
    f.n   = (is48 ? 6144 : 6272) * mult;
    f.cts = is48 ? 74250 : 82500;
    f.mod_ = f.cts * (dsd ? 56 : 128);
    f.cc  = (ch == 2) ? 1 : (ch == 6) ? 5 : 7;
    f.ca  = (ch == 2) ? 0 : (ch == 6) ? 8'h0B : 8'h13;
    f.sp  = (ch == 2) ? 1 : (ch == 6) ? 7 : 15;
    f.sf  = dsd ? 2 : 0;
    case (fs)
      44100: f.csf = 4'b0000;  48000: f.csf = 4'b0010;  88200: f.csf = 4'b1000;
      96000: f.csf = 4'b1010; 176400: f.csf = 4'b1100; 192000: f.csf = 4'b1110;
    endcase
    // ALSA FL FR RL RR FC LFE SL SR. Slots 5/6 are the side pair in 7.1 and the
    // only surround pair in 5.1; slots 7/8 are the rear pair.
    f.map = (ch == 2) ? '{0,1,8,8,8,8,8,8} : (ch == 6) ? '{0,1,5,4,2,3,8,8} : '{0,1,5,4,6,7,2,3};
  endtask

  task automatic start(input int preroll, input int target);
    logic [31:0] r, m;
    chk = 0;
    wreg(8'h08, 32'h4);
    repeat (40) @(posedge aclk);
    rreg(8'h0C, r);
    if (r[2] != 1 || r[3] != 0) fail("flush handshake");
    for (int i = 0; i < BUF; i++) mem[i] = $urandom;
    for (int s = 0; s < 8; s++) m[4*s +: 4] = f.map[s];
    wreg(8'h18, f.dsd | (f.ch != 2) << 1 | f.sp << 2 | f.ch << 6 | f.cc << 10 | f.sf << 13 | f.csf << 16 | f.ca << 20);
    wreg(8'h1C, f.n); wreg(8'h20, f.cts); wreg(8'h24, f.mod_); wreg(8'h28, m); wreg(8'h2C, preroll);
    wreg(8'h30, BASE); wreg(8'h34, BUF); wreg(8'h38, PER); wreg(8'h44, target);
    wreg(8'h14, 32'h1F);
    // let packets of the previous format leave
    repeat (4000) @(posedge pclk);
    started = 0; widx = 0; n_smp = 0; n_aif = 0; n_avi = 0; n_acr = 0; csn = 0; seen_aif = 0; n_idle_after = 0;
    chk = 1;
    wreg(8'h08, 32'h1);
    wreg(8'h08, 32'h3);
  endtask

  task automatic run_fmt(input bit dsd, input int ch, input int fs, input real ms);
    logic [31:0] r;
    real exp_n;
    setup(dsd, ch, fs);
    start(20, 256);
    #(ms * 1ms);
    rreg(8'h48, r);
    if (r != 0) fail($sformatf("%0d underruns", r));
    rreg(8'h14, r);
    if (r[3] || r[4]) fail("bus error or overflow flagged");
    exp_n = real'(t_last - t_first) * f.n / f.mod_;
    if (n_smp < exp_n - 6 || n_smp > exp_n + 6) fail($sformatf("rate: %0d packets, expected %0.1f", n_smp, exp_n));
    if (!started || n_idle_after != 0) fail($sformatf("started=%0d gaps=%0d", started, n_idle_after));
    if (n_aif < 1 || n_acr < 1) fail("missing ACR or Audio InfoFrame");
    $display("%s %0d ch %6d Hz: %0d packets, %0d source units bit-exact, %0d ACR, %0d AIF, max island %0d, errors %0d",
             dsd ? "DSD" : "PCM", ch, fs, n_smp, widx, n_acr, n_aif, sink.max_island, errors + sink.errors);
  endtask

  initial begin
    logic [31:0] r, p0, p1;
    int w0, irqs;
    #200 arst <= 0; #100 prst <= 0;
    rreg(8'h00, r); if (r != 32'h52414844) fail("ID");
    screen.wreg(8'h18, screen.FB0); screen.wreg(8'h08, 1); screen.shown = screen.FB0;
    fork begin repeat (2) @(posedge pf); #1us; screen.checking = 1; end join_none
    #30us;
    begin
      automatic int rates [6] = '{44100, 48000, 88200, 96000, 176400, 192000};
      automatic int chans [3] = '{2, 6, 8};
      foreach (chans[c]) foreach (rates[i]) run_fmt(0, chans[c], rates[i], 5.0);
    end
    run_fmt(1, 2, 44100, 5.0);
    run_fmt(1, 6, 44100, 20.0);     // long enough for whole frames and ring wraps

    // Position and period interrupt
    wreg(8'h10, 32'h1); wreg(8'h14, 32'h1F);
    irqs = 0; rreg(8'h3C, p0);
    repeat (6) begin
      wait (irq); irqs++; wreg(8'h14, 32'h1); wait (!irq);
      rreg(8'h3C, p1);
      if (p1 % PER > 256) fail($sformatf("period irq at position %0d", p1));
    end

    // Starve the DMA: must flag underrun, then carry on without losing a bit
    n_idle_after = 0; w0 = widx;
    stall = 1; #3ms; stall = 0; #3ms;
    rreg(8'h48, r);
    if (r == 0 || n_idle_after == 0) fail("underrun not detected");
    if (widx <= w0) fail("did not resume after underrun");
    $display("DSD underrun: %0d counted, %0d silent packets, resumed bit-exact, errors %0d", r, n_idle_after, errors);

    // Pause and resume with audio still on
    wreg(8'h08, 32'h1); #3ms; n_idle_after = 0; rreg(8'h48, p0);
    #1ms; rreg(8'h48, p1); w0 = widx;
    if (p0 != p1) fail("underrun counted while paused");
    if (n_idle_after == 0) fail("clock and packets stopped during pause");
    wreg(8'h08, 32'h3); #2ms;
    if (widx <= w0) fail("did not resume after pause");
    $display("Pause/resume: errors %0d", errors);

    // Seek: flush and restart at an arbitrary point with audio left running
    for (int k = 0; k < 12; k++) begin
      wreg(8'h08, 32'h1);
      do rreg(8'h0C, r); while (r[3]);
      wreg(8'h08, 32'h5);
      do rreg(8'h0C, r); while (!r[2]);
      #60us;                              // let queued packets leave
      for (int i = 0; i < BUF; i++) mem[i] = $urandom;
      started = 0; widx = 0; n_idle_after = 0;
      wreg(8'h08, 32'h1); wreg(8'h08, 32'h3);
      #(400us + $urandom_range(0, 50) * 1us);
      if (!started || n_idle_after != 0) fail("restart after seek");
    end
    $display("Seek x12: errors %0d", errors);

    // Hot plug
    wreg(8'h14, 32'h1F); hpd = 1; #1us; rreg(8'h14, r); if (!r[1]) fail("hpd event");

    screen.rreg(8'h1C, r); if (r != 0) fail($sformatf("%0d late frames", r));
    if (pixels < 5*1280*720) fail("too few pixels checked");
    $display("Screen: %0d pixels checked, %0d late frames", pixels, r);
    if (sink.n_frames < 2) fail("no full video frames seen");
    $display("Video: %0d frames, %0d lines, %0d islands", sink.n_frames, sink.n_lines, sink.n_islands);
    if (errors + sink.errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED: %0d core, %0d link errors", errors, sink.errors);
    $finish;
  end
endmodule
