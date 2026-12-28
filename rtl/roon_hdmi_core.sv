// Everything between the PS7 AXI ports and the TMDS words.
module roon_hdmi_core
  import hdmi_pkg::*;
#(
  parameter int AW = 10          // FIFO depth 2**AW 64-bit words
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

  // AXI3 read master: audio buffer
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
  input  logic        hpd_async,

  // Pixel domain
  input  logic            pclk,
  input  logic            prst,
  input  logic            locked,
  output logic [10:0]     pix_x,
  output logic [9:0]      pix_y,
  output logic            pix_frame,
  input  logic [23:0]     pix_rgb,
  output logic [2:0][9:0] tmds
);
  audio_cfg_t  cfg;
  logic        audio_en, dma_run, flush, tone_en;
  logic [31:0] base;
  logic [23:0] size, period, pos;
  logic [AW:0] level, target;
  logic        wen;
  logic [63:0] wdata;
  logic        ev_period, ev_err, ev_under, ev_over, busy;
  logic        hpd_s, lock_s, flush_ack;

  axi_regs #(.AW(AW)) u_regs (
    .clk(aclk), .rst(arst),
    .awvalid(s_awvalid), .awready(s_awready), .awaddr(s_awaddr), .awid(s_awid),
    .wvalid(s_wvalid), .wready(s_wready), .wdata(s_wdata), .wstrb(s_wstrb), .wlast(s_wlast),
    .bvalid(s_bvalid), .bready(s_bready), .bid(s_bid),
    .arvalid(s_arvalid), .arready(s_arready), .araddr(s_araddr), .arid(s_arid), .arlen(s_arlen),
    .rvalid(s_rvalid), .rready(s_rready), .rdata(s_rdata), .rid(s_rid), .rlast(s_rlast),
    .audio_en, .dma_run, .flush, .tone_en, .cfg, .base, .size, .period, .fifo_target(target),
    .locked(lock_s), .hpd(hpd_s), .flush_ack, .dma_busy(busy), .pos, .fifo_level(level),
    .ev_period, .ev_underrun(ev_under), .ev_bus_error(ev_err), .ev_overflow(ev_over), .irq);

  axi_ring_reader #(.AW(AW)) u_reader (
    .clk(aclk), .rst(arst), .run(dma_run && !flush), .clear(flush), .base, .size, .period,
    .pos, .period_irq(ev_period), .bus_error(ev_err), .busy,
    .fifo_level(level), .fifo_target(target), .fifo_wen(wen), .fifo_wdata(wdata),
    .arvalid(m_arvalid), .arready(m_arready), .araddr(m_araddr), .arlen(m_arlen),
    .rvalid(m_rvalid), .rready(m_rready), .rdata(m_rdata), .rresp(m_rresp), .rlast(m_rlast));

  // ---- Clock crossing ------------------------------------------------------
  logic en_p, run_p, flush_p, tone_p, underrun_p, overflow_p;
  cdc_sync u_s_en    (.clk(pclk), .d(audio_en), .q(en_p));
  cdc_sync u_s_run   (.clk(pclk), .d(dma_run),  .q(run_p));
  cdc_sync #(.INIT(1'b1)) u_s_flush (.clk(pclk), .d(flush), .q(flush_p));
  cdc_sync u_s_tone  (.clk(pclk), .d(tone_en),  .q(tone_p));
  cdc_sync u_s_fack  (.clk(aclk), .d(flush_p),  .q(flush_ack));
  cdc_sync u_s_hpd   (.clk(aclk), .d(hpd_async), .q(hpd_s));
  cdc_sync u_s_lock  (.clk(aclk), .d(locked),   .q(lock_s));
  cdc_pulse u_p_under (.src_clk(pclk), .src_pulse(underrun_p), .dst_clk(aclk), .dst_pulse(ev_under));
  cdc_pulse u_p_over  (.src_clk(pclk), .src_pulse(overflow_p), .dst_clk(aclk), .dst_pulse(ev_over));

  logic        f_valid, f_ready;
  logic [63:0] f_data;
  async_fifo #(.WIDTH(64), .AW(AW)) u_fifo (
    .wclk(aclk), .wrst(arst || flush), .wen, .wdata, .wlevel(level),
    .rclk(pclk), .rrst(prst || flush_p), .rvalid(f_valid), .rdata(f_data), .rready(f_ready));

  // ---- Pixel domain --------------------------------------------------------
  // The only place configuration crosses: sampled while audio is off, which is
  // when software is allowed to change it.
  audio_cfg_t cfg_p;
  always_ff @(posedge pclk) if (!en_p) cfg_p <= cfg;

  // 64 to 32 bits, low word first
  logic        half, d_ready;
  logic        g_valid, g_ready;
  logic [31:0] g_data;
  logic        s_valid, s_ready;
  logic [31:0] s_data;
  always_ff @(posedge pclk) begin
    if (prst || flush_p)          half <= 1'b0;
    else if (f_valid && d_ready)  half <= ~half;
  end
  assign f_ready = d_ready && half;

  tone_gen u_tone (
    .clk(pclk), .en(tone_p && en_p), .dsd(cfg_p.dsd), .nch(cfg_p.nch), .ch_on(8'hFF),
    .rate_shift(cfg_p.dsd ? 2'd1 : cfg_p.n > 20'd12544 ? 2'd2 : cfg_p.n > 20'd6272 ? 2'd1 : 2'd0),
    .m_valid(g_valid), .m_data(g_data), .m_ready(g_ready));

  assign s_valid = tone_p ? g_valid : f_valid && !flush_p;
  assign s_data  = tone_p ? g_data  : half ? f_data[63:32] : f_data[31:0];
  assign g_ready = tone_p && s_ready;
  assign d_ready = !tone_p && s_ready && !flush_p;

  hdmi_tx u_tx (
    .clk(pclk), .rst(prst), .cfg(cfg_p), .audio_en(en_p), .flush(flush_p && !tone_p), .running(run_p),
    .s_valid, .s_data, .s_ready, .underrun(underrun_p), .overflow(overflow_p),
    .pix_x, .pix_y, .frame_start(pix_frame), .pix_rgb, .tmds);
endmodule
