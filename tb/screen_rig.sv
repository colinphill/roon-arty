// screen_core with a register driver and a memory whose contents are a hash of
// the address, so a wrong, stale or shifted word cannot go unnoticed.
module screen_rig (
  input  logic        aclk, arst, pclk, prst,
  input  logic [10:0] px,
  input  logic [9:0]  py,
  input  logic        pf,
  output logic [23:0] rgb
);
  localparam logic [31:0] FB0 = 32'h1800_0000, FB1 = 32'h1840_0000;
  localparam int FRAME = 1280*720*4;

  logic        awv=0, awr, wv=0, wr, bv, arv=0, arr, rv, rl;
  logic [31:0] awa=0, wd=0, ara=0, rd;
  logic        mv, mr=0, mrv=0, mrr, mrl=0, irq;
  logic [31:0] ma;
  logic [3:0]  ml;
  logic [63:0] md=0;
  logic [1:0]  mresp=0;

  screen_core dut (
    .aclk, .arst,
    .s_awvalid(awv), .s_awready(awr), .s_awaddr(awa), .s_awid(12'h1), .s_wvalid(wv), .s_wready(wr),
    .s_wdata(wd), .s_wstrb(4'hF), .s_wlast(1'b1), .s_bvalid(bv), .s_bready(1'b1), .s_bid(),
    .s_arvalid(arv), .s_arready(arr), .s_araddr(ara), .s_arid(12'h2), .s_arlen(4'd0),
    .s_rvalid(rv), .s_rready(1'b1), .s_rdata(rd), .s_rid(), .s_rlast(rl),
    .m_arvalid(mv), .m_arready(mr), .m_araddr(ma), .m_arlen(ml), .m_rvalid(mrv), .m_rready(mrr),
    .m_rdata(md), .m_rresp(mresp), .m_rlast(mrl),
    .irq, .pclk, .prst, .locked(!prst), .pix_x(px), .pix_y(py), .pix_frame(pf), .pix_rgb(rgb));

  // ---- Memory: one word per 4 bytes, up to 8 bursts queued ----
  function automatic logic [31:0] word(input logic [31:0] a);
    logic [31:0] h = a >> 2;
    h = h * 32'h9E37_79B1; h ^= h >> 15; h = h * 32'h85EB_CA77; h ^= h >> 13;
    return h;
  endfunction

  int  lat = 40, gap = 0;      // cycles from request to first beat; % chance of a gap per beat
  bit  stall = 0, inject_err = 0;
  int  bad = 0, bursts = 0, max_q = 0;
  logic [31:0] q [$];
  longint      due [$];
  longint      cyc = 0;
  always @(posedge aclk) begin
    cyc++;
    mr <= (q.size() < 7) && !stall && ($urandom_range(0, 3) != 0);
    if (mv && mr) begin
      if (ma[6:0] != 0 || ml != 15) begin bad++; $display("SCREEN: burst shape %h", ma); end
      if (!((ma >= FB0 && ma < FB0 + FRAME) || (ma >= FB1 && ma < FB1 + FRAME))) begin
        bad++; $display("SCREEN: read outside the pictures: %h", ma);
      end
      q.push_back(ma); due.push_back(cyc + lat); bursts++;
      if (q.size() > max_q) max_q = q.size();
    end
  end
  initial forever begin
    logic [31:0] a;
    @(posedge aclk);
    if (q.size() > 0 && cyc >= due[0] && !stall) begin
      a = q[0];
      for (int i = 0; i < 16; i++) begin
        while ($urandom_range(1, 100) <= gap) begin mrv <= 0; @(posedge aclk); end
        md <= {word(a + 8*i + 4), word(a + 8*i)}; mrv <= 1; mrl <= (i == 15);
        mresp <= (inject_err && i == 3) ? 2'b10 : 2'b00;
        if (i == 15) begin void'(q.pop_front()); void'(due.pop_front()); end
        @(posedge aclk);
      end
      mrv <= 0; mrl <= 0; mresp <= 0;
    end
  end

  // ---- Registers ----
  task automatic wreg(input logic [7:0] a, input logic [31:0] d);
    @(posedge aclk); awv <= 1; awa <= a; wv <= 1; wd <= d;
    fork
      begin do @(posedge aclk); while (!awr); awv <= 0; end
      begin do @(posedge aclk); while (!wr);  wv  <= 0; end
    join
    while (!bv) @(posedge aclk);
    @(posedge aclk);
  endtask
  task automatic rreg(input logic [7:0] a, output logic [31:0] d);
    @(posedge aclk); arv <= 1; ara <= a;
    do @(posedge aclk); while (!arr); arv <= 0;
    while (!rv) @(posedge aclk);
    d = rd;
    @(posedge aclk);
  endtask

  // ---- What the receiver should see ----
  bit          checking = 0;
  logic [31:0] shown = 0;                 // picture on screen, 0 for black
  function automatic logic [23:0] expected(input int x, input int y);
    logic [31:0] w = word(shown + 4*(1280*y + x));
    logic [23:0] e;
    if (shown == 0) return 24'h101010;
    for (int c = 0; c < 3; c++) e[8*c +: 8] = 8'(16 + int'($floor(real'(w[8*c +: 8]) * 219.0 / 255.0 + 0.5)));
    return e;
  endfunction
endmodule
