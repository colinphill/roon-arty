// Register file behind an AXI3 slave port (PS7 M_AXI_GP0). See docs/registers.md.
module axi_regs
  import hdmi_pkg::*;
#(
  parameter int AW = 10
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        awvalid,
  output logic        awready,
  input  logic [31:0] awaddr,
  input  logic [11:0] awid,
  input  logic        wvalid,
  output logic        wready,
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,
  input  logic        wlast,
  output logic        bvalid,
  input  logic        bready,
  output logic [11:0] bid,
  input  logic        arvalid,
  output logic        arready,
  input  logic [31:0] araddr,
  input  logic [11:0] arid,
  input  logic [3:0]  arlen,
  output logic        rvalid,
  input  logic        rready,
  output logic [31:0] rdata,
  output logic [11:0] rid,
  output logic        rlast,

  // Control
  output logic        audio_en,
  output logic        dma_run,
  output logic        flush,
  output logic        tone_en,
  output audio_cfg_t  cfg,
  output logic [31:0] base,
  output logic [23:0] size,
  output logic [23:0] period,
  output logic [AW:0] fifo_target,

  // Status, all synchronous to clk
  input  logic        locked,
  input  logic        hpd,
  input  logic        flush_ack,
  input  logic        dma_busy,
  input  logic [23:0] pos,
  input  logic [AW:0] fifo_level,
  input  logic        ev_period,
  input  logic        ev_underrun,
  input  logic        ev_bus_error,
  input  logic        ev_overflow,
  output logic        irq
);
  localparam logic [31:0] ID      = 32'h52414844;   // "RAHD"
  localparam logic [31:0] VERSION = 32'h0001_0000;

  // Interrupt sources: 0 period, 1 hot plug change, 2 underrun, 3 bus error,
  // 4 packet queue overflow
  logic [4:0]  irq_en, irq_stat, ev;
  logic        hpd_q;
  logic [15:0] underruns;
  assign ev = {ev_overflow, ev_bus_error, ev_underrun, hpd ^ hpd_q, ev_period};

  // ---- Write channel -------------------------------------------------------
  logic        aw_have;
  logic [5:0]  wa;
  logic        we;
  assign awready = !aw_have && !bvalid;
  assign wready  = aw_have && !bvalid;
  assign we      = wvalid && wready;

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] d,
                                        input logic [3:0] be);
    for (int i = 0; i < 4; i++) merge[8*i +: 8] = be[i] ? d[8*i +: 8] : old[8*i +: 8];
  endfunction

  logic [31:0] r_ctrl, r_fmt, r_slot, r_base;
  logic [23:0] r_size, r_period, r_mod;
  logic [19:0] r_n, r_cts, r_pre;
  logic [AW:0] r_target;

  assign {tone_en, flush, dma_run, audio_en} = r_ctrl[3:0];
  assign base        = r_base;
  assign size        = r_size;
  assign period      = r_period;
  assign fifo_target = r_target;
  always_comb begin
    cfg.dsd      = r_fmt[0];
    cfg.layout   = r_fmt[1];
    cfg.sp       = r_fmt[5:2];
    cfg.nch      = r_fmt[9:6];
    cfg.cc       = r_fmt[12:10];
    cfg.sf       = r_fmt[15:13];
    cfg.cs_freq  = r_fmt[19:16];
    cfg.ca       = r_fmt[27:20];
    cfg.slot_map = r_slot;
    cfg.n        = r_n;
    cfg.cts      = r_cts;
    cfg.modulus  = r_mod;
    cfg.preroll  = r_pre;
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      aw_have   <= 1'b0;
      bvalid    <= 1'b0;
      bid       <= '0;
      wa        <= '0;
      r_ctrl    <= 32'h4;          // flush asserted
      r_fmt     <= '0;
      r_slot    <= 32'h7654_3210;
      r_base    <= '0;
      r_size    <= '0;
      r_period  <= '0;
      r_n       <= 20'd6144;
      r_cts     <= 20'd74250;
      r_mod     <= 24'd9504000;
      r_pre     <= '0;
      r_target  <= (AW+1)'(2**(AW-1));
      irq_en    <= '0;
      irq_stat  <= '0;
      hpd_q     <= 1'b0;
      underruns <= '0;
      irq       <= 1'b0;
    end else begin
      hpd_q    <= hpd;
      irq_stat <= irq_stat | ev;
      irq      <= |(irq_stat & irq_en);
      if (ev_underrun) underruns <= underruns + 1'b1;

      if (awvalid && awready) begin
        aw_have <= 1'b1;
        wa      <= awaddr[7:2];
        bid     <= awid;
      end
      if (we) begin
        wa <= wa + 1'b1;
        if (wlast) begin
          aw_have <= 1'b0;
          bvalid  <= 1'b1;
        end
        case (wa)
          6'h02: r_ctrl   <= merge(r_ctrl, wdata, wstrb);
          6'h04: irq_en   <= 5'(merge(32'(irq_en), wdata, wstrb));
          6'h05: irq_stat <= (irq_stat & ~5'(merge('0, wdata, wstrb))) | ev;
          6'h06: r_fmt    <= merge(r_fmt, wdata, wstrb);
          6'h07: r_n      <= 20'(merge(32'(r_n), wdata, wstrb));
          6'h08: r_cts    <= 20'(merge(32'(r_cts), wdata, wstrb));
          6'h09: r_mod    <= 24'(merge(32'(r_mod), wdata, wstrb));
          6'h0A: r_slot   <= merge(r_slot, wdata, wstrb);
          6'h0B: r_pre    <= 20'(merge(32'(r_pre), wdata, wstrb));
          6'h0C: r_base   <= merge(r_base, wdata, wstrb);
          6'h0D: r_size   <= 24'(merge(32'(r_size), wdata, wstrb));
          6'h0E: r_period <= 24'(merge(32'(r_period), wdata, wstrb));
          6'h11: r_target <= (AW+1)'(merge(32'(r_target), wdata, wstrb));
          default: ;
        endcase
      end
      if (bvalid && bready) bvalid <= 1'b0;
    end
  end

  // ---- Read channel --------------------------------------------------------
  logic [5:0]  ra;
  logic [3:0]  rcnt;
  logic        rbusy;
  logic [31:0] rmux;
  assign arready = !rbusy;

  always_comb begin
    case (ra)
      6'h00:   rmux = ID;
      6'h01:   rmux = VERSION;
      6'h02:   rmux = r_ctrl;
      6'h03:   rmux = {28'd0, dma_busy, flush_ack, hpd, locked};
      6'h04:   rmux = 32'(irq_en);
      6'h05:   rmux = 32'(irq_stat);
      6'h06:   rmux = r_fmt;
      6'h07:   rmux = 32'(r_n);
      6'h08:   rmux = 32'(r_cts);
      6'h09:   rmux = 32'(r_mod);
      6'h0A:   rmux = r_slot;
      6'h0B:   rmux = 32'(r_pre);
      6'h0C:   rmux = r_base;
      6'h0D:   rmux = 32'(r_size);
      6'h0E:   rmux = 32'(r_period);
      6'h0F:   rmux = 32'(pos);
      6'h10:   rmux = 32'(fifo_level);
      6'h11:   rmux = 32'(r_target);
      6'h12:   rmux = 32'(underruns);
      default: rmux = '0;
    endcase
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      rbusy  <= 1'b0;
      rvalid <= 1'b0;
      rlast  <= 1'b0;
      rid    <= '0;
      ra     <= '0;
      rcnt   <= '0;
      rdata  <= '0;
    end else begin
      if (arvalid && arready) begin
        rbusy <= 1'b1;
        ra    <= araddr[7:2];
        rid   <= arid;
        rcnt  <= arlen;
      end
      if (rbusy && !rvalid) begin
        rvalid <= 1'b1;
        rdata  <= rmux;
        rlast  <= (rcnt == 0);
      end else if (rvalid && rready) begin
        rvalid <= 1'b0;
        ra     <= ra + 1'b1;
        rcnt   <= rcnt - 1'b1;
        if (rlast) rbusy <= 1'b0;
      end
    end
  end
endmodule
