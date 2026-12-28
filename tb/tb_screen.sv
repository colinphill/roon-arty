// Screen path on its own terms: page flips, slow and stalled memory, switching
// off and on, bus errors, loss of the pixel clock. 7.1 192 kHz audio runs all
// the while and must not notice.
module tb_screen;
  import hdmi_codes_pkg::*;
  logic aclk = 0, pclk = 0, arst = 1, prst = 1;
  always #5ns     aclk = ~aclk;
  always #6.734ns pclk = ~pclk;

  int errors = 0;
  function void fail(string s);
    errors++;
    if (errors < 30) $display("ERROR %0t: %s", $time, s);
  endfunction

  // Audio registers through the splitter, together with the screen's
  logic [31:0] awa=0, wd=0, ara=0, rd;
  logic awv=0, awr, wv=0, wr, bv, arv=0, arr, rv;
  logic [1:0] p_awv, p_awr, p_wv, p_wr, p_bv, p_br, p_arv, p_arr, p_rv, p_rr, p_rl;
  logic [1:0][31:0] p_rd;
  logic [1:0][11:0] p_bid, p_rid;
  logic [11:0] bid, rid;
  axi_split split (
    .clk(aclk), .rst(arst), .awvalid(awv), .awready(awr), .awsel(awa[12]), .wvalid(wv), .wready(wr),
    .bvalid(bv), .bready(1'b1), .bid, .arvalid(arv), .arready(arr), .arsel(ara[12]),
    .rvalid(rv), .rready(1'b1), .rdata(rd), .rid, .rlast(),
    .m_awvalid(p_awv), .m_awready(p_awr), .m_wvalid(p_wv), .m_wready(p_wr), .m_bvalid(p_bv), .m_bready(p_br),
    .m_bid(p_bid), .m_arvalid(p_arv), .m_arready(p_arr), .m_rvalid(p_rv), .m_rready(p_rr),
    .m_rdata(p_rd), .m_rid(p_rid), .m_rlast(p_rl));

  logic        mv, mrv=0, mrr, mrl=0;
  logic [31:0] ma;
  logic [63:0] md=0;
  logic [2:0][9:0] tmds;
  logic [10:0] px; logic [9:0] py; logic pf; logic [23:0] rgb;
  roon_hdmi_core core (
    .aclk, .arst,
    .s_awvalid(p_awv[0]), .s_awready(p_awr[0]), .s_awaddr(awa), .s_awid(12'h5A), .s_wvalid(p_wv[0]), .s_wready(p_wr[0]),
    .s_wdata(wd), .s_wstrb(4'hF), .s_wlast(1'b1), .s_bvalid(p_bv[0]), .s_bready(p_br[0]), .s_bid(p_bid[0]),
    .s_arvalid(p_arv[0]), .s_arready(p_arr[0]), .s_araddr(ara), .s_arid(12'h33), .s_arlen(4'd0),
    .s_rvalid(p_rv[0]), .s_rready(p_rr[0]), .s_rdata(p_rd[0]), .s_rid(p_rid[0]), .s_rlast(p_rl[0]),
    .m_arvalid(mv), .m_arready(1'b1), .m_araddr(ma), .m_arlen(), .m_rvalid(mrv), .m_rready(mrr),
    .m_rdata(md), .m_rresp(2'b00), .m_rlast(mrl),
    .irq(), .hpd_async(1'b1), .pclk, .prst, .locked(!prst), .pix_x(px), .pix_y(py), .pix_frame(pf), .pix_rgb(rgb), .tmds);
  // Page 1 here is a second register block, to prove the routing
  screen_regs page1 (
    .clk(aclk), .rst(arst), .awvalid(p_awv[1]), .awready(p_awr[1]), .awaddr(awa), .awid(12'h5A), .wvalid(p_wv[1]),
    .wready(p_wr[1]), .wdata(wd), .wstrb(4'hF), .wlast(1'b1), .bvalid(p_bv[1]), .bready(p_br[1]), .bid(p_bid[1]),
    .arvalid(p_arv[1]), .arready(p_arr[1]), .araddr(ara), .arid(12'h33), .arlen(4'd0), .rvalid(p_rv[1]),
    .rready(p_rr[1]), .rdata(p_rd[1]), .rid(p_rid[1]), .rlast(p_rl[1]), .enable(), .base(), .locked(1'b1),
    .busy(1'b0), .ev_frame(1'b0), .ev_late(1'b0), .ev_bus_error(1'b0), .irq());

  screen_rig s (.aclk, .arst, .pclk, .prst, .px, .py, .pf, .rgb);
  logic en = 0;
  hdmi_sink sink (.clk(pclk), .en, .tmds);

  // Audio memory: word k of the ring holds {k, 8'h00}
  initial forever begin
    logic [31:0] a;
    @(posedge aclk);
    if (mv) begin
      a = ma;
      repeat (20) @(posedge aclk);
      for (int i = 0; i < 16; i++) begin
        md <= {16'd0, 14'(a[15:2] + 2*i + 1), 2'd0, 16'd0, 14'(a[15:2] + 2*i), 2'd0} << 8;
        mrv <= 1; mrl <= (i == 15);
        @(posedge aclk);
      end
      mrv <= 0; mrl <= 0;
    end
  end
  int n_aud = 0, prev = -1;
  bit chk_audio = 0;
  always @(posedge pclk) while (sink.pkts.size() > 0) begin
    automatic rx_pkt_t p = sink.pkts.pop_front();
    if (chk_audio && p.hb[0] == 8'h02) begin
      automatic int v = {p.pb[2], p.pb[1], p.pb[0]};       // front left
      if (prev >= 0 && v != (prev + 32) % 65536) fail($sformatf("audio jumped from %0d to %0d", prev, v));
      prev = v; n_aud++;
    end
  end

  task automatic wreg(input logic [15:0] a, input logic [31:0] d);
    @(posedge aclk); awv <= 1; awa <= a; wv <= 1; wd <= d;
    fork
      begin do @(posedge aclk); while (!awr); awv <= 0; end
      begin do @(posedge aclk); while (!wr);  wv  <= 0; end
    join
    while (!bv) @(posedge aclk);
    if (bid != 12'h5A) fail("write ID");
    @(posedge aclk);
  endtask
  task automatic rreg(input logic [15:0] a, output logic [31:0] d);
    @(posedge aclk); arv <= 1; ara <= a;
    do @(posedge aclk); while (!arr); arv <= 0;
    while (!rv) @(posedge aclk);
    d = rd; if (rid != 12'h33) fail("read ID");
    @(posedge aclk);
  endtask

  // Pixel checks. In "ragged" mode a frame may turn black part way, once.
  int  pixels = 0, black = 0, wrong = 0;
  bit  ragged = 0, gone = 0;
  always @(sink.pix_ev) if (s.checking) begin
    if (sink.pix_col == 0 && sink.pix_row == 0) gone = 0;
    pixels++;
    if (sink.last_pixel !== s.expected(sink.pix_col, sink.pix_row) || gone) begin
      if (ragged && sink.last_pixel == 24'h101010) begin black++; gone = 1; end
      else fail($sformatf("pixel %0d,%0d is %h, want %h", sink.pix_col, sink.pix_row, sink.last_pixel,
                          s.expected(sink.pix_col, sink.pix_row)));
    end
  end
  task automatic frames(input int n);
    repeat (n) @(posedge pf);
    #2us;                        // take-up of a new base
  endtask
  task automatic report(input string what);
    logic [31:0] r;
    s.rreg(8'h1C, r);
    $display("%s: %0d pixels, %0d black, late count %0d, errors %0d", what, pixels, black, r, errors + sink.errors);
    pixels = 0; black = 0;
  endtask

  // One frame straight from the core. px, py sampled before the clock edge;
  // the colour for them appears just after it.
  task automatic probe(input bit black_ok);
    wrong = 0; black = 0;
    for (int k = 0; k < 1280*720; k++) begin
      int x, y;
      do begin @(posedge pclk); x = px; y = py; end while (!(x < 1280 && y < 720));
      #1ps;
      if (black_ok && rgb === 24'h101010) black++;
      else if (rgb !== s.expected(x, y)) wrong++;
    end
  endtask

  initial begin
    logic [31:0] r, r2;
    #200 arst <= 0; #100 prst <= 0; en = 1;
    // Register routing
    rreg(16'h0000, r); if (r != 32'h52414844) fail("audio ID");
    rreg(16'h1000, r); if (r != 32'h52415343) fail("screen ID");
    wreg(16'h1018, 32'h1234_5680); wreg(16'h0030, 32'h1000_0000);
    rreg(16'h1018, r); rreg(16'h0030, r2);
    if (r != 32'h1234_5680 || r2 != 32'h1000_0000) fail("register routing");
    // 7.1 192 kHz from a 64 KB ring
    wreg(16'h0018, 1<<1 | 15<<2 | 8<<6 | 7<<10 | 14<<16 | 'h13<<20);
    wreg(16'h001C, 24576); wreg(16'h0020, 74250); wreg(16'h0024, 9504000); wreg(16'h0028, 32'h7654_3210);
    wreg(16'h002C, 20); wreg(16'h0034, 65536); wreg(16'h0038, 8192); wreg(16'h0044, 256);
    wreg(16'h0008, 1); wreg(16'h0008, 3);
    #1ms; chk_audio = 1;

    // Off: black
    frames(2); s.shown = 0; s.checking = 1; frames(1); s.checking = 0; report("Off");

    // A flip on every frame, reported by interrupt
    s.wreg(8'h10, 1); s.wreg(8'h18, s.FB0); s.wreg(8'h08, 1); frames(1);
    s.checking = 1;
    for (int i = 0; i < 6; i++) begin
      s.shown = (i % 2) ? s.FB1 : s.FB0;
      s.rreg(8'h0C, r); if (r[1]) fail("flip still pending");
      #5ms;
      s.wreg(8'h18, (i % 2) ? s.FB0 : s.FB1);          // mid-picture: must not tear
      s.rreg(8'h0C, r); if (!r[1]) fail("flip not pending");
      s.wreg(8'h14, 7);
      wait (s.irq); s.checking = 0; #1us;
      s.rreg(8'h0C, r); if (r[1]) fail("interrupt before the flip"); s.checking = 1;
    end
    report("Flips");
    s.wreg(8'h18, s.FB0); s.checking = 0; frames(1); s.shown = s.FB0; s.checking = 1;

    // Slow memory that still keeps up
    s.lat = 120; s.gap = 30; frames(2);
    s.rreg(8'h1C, r); if (r != 0) fail("late frames with memory fast enough");
    report("Slow memory");

    // Far too slow: ragged, never wrong
    ragged = 1; s.lat = 400; s.gap = 60; frames(3);
    s.rreg(8'h1C, r); if (r == 0 || black == 0) fail("shortfall not reported");
    report("Too slow");
    s.lat = 40; s.gap = 0; frames(1); ragged = 0; frames(2);
    report("Recovered");

    // Stall for 25 ms, across a frame boundary with bursts in flight
    ragged = 1; #4ms; s.stall = 1; #25ms; s.stall = 0; frames(1); #1us; ragged = 0; frames(2);
    report("Stalled and recovered");

    // Off and on at awkward moments; when off and idle, no reads may follow
    s.checking = 0;
    for (int i = 0; i < 40; i++) begin
      s.wreg(8'h08, 0);
      if (i % 4 == 0) begin
        do s.rreg(8'h0C, r); while (r[2]);
        r = s.bursts; #20us; if (s.bursts != r) fail("read after switching off");
      end
      s.wreg(8'h08, 1);
      #($urandom_range(0, 3000) * 1us / (1 + 999 * (i % 2)));
    end
    frames(2); s.rreg(8'h1C, r2); s.checking = 1; frames(2);
    s.rreg(8'h1C, r); if (r != r2) fail("late frames after switching on");
    report("Off and on");

    // Bus error is flagged and passes
    s.wreg(8'h14, 7); s.inject_err = 1; #10us; s.inject_err = 0; #1us;
    s.rreg(8'h14, r); if (!r[2]) fail("bus error not flagged");

    if (s.bad != 0) fail("memory protocol");
    rreg(16'h0048, r); if (r != 0) fail($sformatf("%0d audio underruns", r));
    if (n_aud < 60000) fail("too little audio");
    $display("Audio: %0d packets in sequence, %0d underruns; at most %0d picture bursts queued", n_aud, r, s.max_q);

    // Lose the pixel clock and get it back: picture must be whole again
    s.checking = 0; chk_audio = 0; en = 0;
    #6ms; prst <= 1; #300us; prst <= 0;
    probe(1); $display("Clock loss, first frame: %0d wrong pixels, %0d black", wrong, black);
    if (wrong != 0) fail("rubbish on screen after clock loss");
    frames(2); probe(0); $display("Later: %0d wrong pixels", wrong);
    if (wrong != 0) fail("picture not whole again after clock loss");

    if (errors + sink.errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED: %0d, %0d link errors", errors, sink.errors);
    $finish;
  end
endmodule
