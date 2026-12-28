// Shows a 1280x720 XRGB8888 picture from memory. Independent of the audio
// path: if data is late, the rest of the frame is black.
module screen_core #(
  parameter int AW = 11            // FIFO depth 2**AW 64-bit words, 3 lines
) (
  input  logic        aclk,
  input  logic        arst,

  // AXI3 slave: registers
  input  logic        s_awvalid,
  output logic        s_awready,
  input  logic [31:0] s_awaddr,
  input  logic [11:0] s_awid,
  input  logic        s_wvalid,
  output logic        s_wready,
  input  logic [31:0] s_wdata,
  input  logic [3:0]  s_wstrb,
  input  logic        s_wlast,
  output logic        s_bvalid,
  input  logic        s_bready,
  output logic [11:0] s_bid,
  input  logic        s_arvalid,
  output logic        s_arready,
  input  logic [31:0] s_araddr,
  input  logic [11:0] s_arid,
  input  logic [3:0]  s_arlen,
  output logic        s_rvalid,
  input  logic        s_rready,
  output logic [31:0] s_rdata,
  output logic [11:0] s_rid,
  output logic        s_rlast,

  // AXI3 read master: picture
  output logic        m_arvalid,
  input  logic        m_arready,
  output logic [31:0] m_araddr,
  output logic [3:0]  m_arlen,
  input  logic        m_rvalid,
  output logic        m_rready,
  input  logic [63:0] m_rdata,
  input  logic [1:0]  m_rresp,
  input  logic        m_rlast,

  output logic        irq,

  // Pixel domain, connected to hdmi_tx
  input  logic        pclk,
  input  logic        prst,
  input  logic        locked,
  input  logic [10:0] pix_x,
  input  logic [9:0]  pix_y,
  input  logic        pix_frame,
  output logic [23:0] pix_rgb
);
  import hdmi_pkg::*;
  localparam logic [23:0] BLACK = 24'h101010;    // limited range

  logic        enable, started, showing, bus_error, busy, flush, flush_ack;
  logic        new_frame, late_p, ev_late, lock_s;
  logic [31:0] base;
  logic [AW:0] level;
  logic        wen;
  logic [63:0] wdata;

  screen_regs u_regs (
    .clk(aclk), .rst(arst),
    .awvalid(s_awvalid), .awready(s_awready), .awaddr(s_awaddr), .awid(s_awid),
    .wvalid(s_wvalid), .wready(s_wready), .wdata(s_wdata), .wstrb(s_wstrb), .wlast(s_wlast),
    .bvalid(s_bvalid), .bready(s_bready), .bid(s_bid),
    .arvalid(s_arvalid), .arready(s_arready), .araddr(s_araddr), .arid(s_arid), .arlen(s_arlen),
    .rvalid(s_rvalid), .rready(s_rready), .rdata(s_rdata), .rid(s_rid), .rlast(s_rlast),
    .enable, .base, .locked(lock_s), .busy, .ev_frame(started), .ev_late, .ev_bus_error(bus_error), .irq);

  axi_frame_reader #(.AW(AW)) u_reader (
    .clk(aclk), .rst(arst), .enable, .base, .new_frame, .started, .showing, .bus_error, .busy,
    .flush, .flush_ack, .fifo_level(level), .fifo_wen(wen), .fifo_wdata(wdata),
    .arvalid(m_arvalid), .arready(m_arready), .araddr(m_araddr), .arlen(m_arlen),
    .rvalid(m_rvalid), .rready(m_rready), .rdata(m_rdata), .rresp(m_rresp), .rlast(m_rlast));

  // ---- Clock crossing ----
  logic flush_p, show_p;
  cdc_sync #(.INIT(1'b1)) u_s_flush (.clk(pclk), .d(flush), .q(flush_p));
  cdc_sync u_s_fack (.clk(aclk), .d(flush_p), .q(flush_ack));
  cdc_sync u_s_show (.clk(pclk), .d(showing), .q(show_p));
  cdc_sync u_s_lock (.clk(aclk), .d(locked), .q(lock_s));
  cdc_pulse u_p_frame (.src_clk(pclk), .src_pulse(pix_frame), .dst_clk(aclk), .dst_pulse(new_frame));
  cdc_pulse u_p_late  (.src_clk(pclk), .src_pulse(late_p), .dst_clk(aclk), .dst_pulse(ev_late));

  logic        f_valid, f_ready;
  logic [63:0] f_data;
  async_fifo #(.WIDTH(64), .AW(AW)) u_fifo (
    .wclk(aclk), .wrst(arst || flush), .wen, .wdata, .wlevel(level),
    .rclk(pclk), .rrst(prst || flush_p), .rvalid(f_valid), .rdata(f_data), .rready(f_ready));

  // ---- Pixel domain ----
  // Full range to 16..235, rounded: 16 + c * 219 / 255
  function automatic logic [7:0] limited(input logic [7:0] c);
    logic [15:0] t;
    t = 16'(c) * 16'd219 + 16'd127;
    return 8'd16 + 8'((t + 16'd1 + (t >> 8)) >> 8);
  endfunction

  logic             have, take, half, live, live_n, synced, active, first;
  logic [1:0][23:0] pair;
  assign f_ready = !have || take;
  assign active  = (pix_x < H_ACTIVE) && (pix_y < V_ACTIVE);
  assign first   = (pix_x == 0) && (pix_y == 0);
  // Decided once, at the first pixel; lost at the first missing one
  assign live_n  = (first ? show_p && synced && !flush_p : live) && have;
  assign take    = active && live_n && half;

  always_ff @(posedge pclk) begin
    late_p <= 1'b0;
    if (prst) begin
      have   <= 1'b0;
      half   <= 1'b0;
      live   <= 1'b0;
      synced <= 1'b0;                  // FIFO pointers disagree until a flush
    end else begin
      if (flush_p) begin
        have   <= 1'b0;
        half   <= 1'b0;
        live   <= 1'b0;
        synced <= 1'b1;
        late_p <= live && show_p;      // restarted mid-picture
      end else begin
        if (f_ready) have <= f_valid;
        if (active) begin
          live   <= live_n;
          half   <= half ^ live_n;
        end
        if (pix_x == H_ACTIVE-1 && pix_y == V_ACTIVE-1) live <= 1'b0;
      end
      if (active && !live_n && show_p && (first || live)) late_p <= 1'b1;
    end
    if (f_ready)
      for (int p = 0; p < 2; p++)
        for (int c = 0; c < 3; c++) pair[p][8*c +: 8] <= limited(f_data[32*p + 8*c +: 8]);
    pix_rgb <= (active && live_n) ? pair[half] : BLACK;
  end
endmodule
