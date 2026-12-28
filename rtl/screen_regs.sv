// Screen registers behind an AXI3 slave port. See docs/registers.md.
module screen_regs (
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

  output logic        enable,
  output logic [31:0] base,
  input  logic        locked,
  input  logic        busy,
  input  logic        ev_frame,      // base has been taken up for a new frame
  input  logic        ev_late,       // a frame was cut short or skipped
  input  logic        ev_bus_error,
  output logic        irq
);
  localparam logic [31:0] ID      = 32'h52415343;   // "RASC"
  localparam logic [31:0] VERSION = 32'h0001_0000;

  logic [2:0]  irq_en, irq_stat, ev;
  logic [15:0] late;
  logic        pending;
  assign ev = {ev_bus_error, ev_late, ev_frame};

  // ---- Write channel ----
  logic       aw_have, we;
  logic [3:0] wa;
  assign awready = !aw_have && !bvalid;
  assign wready  = aw_have && !bvalid;
  assign we      = wvalid && wready;

  // Registers are written as whole words; partial writes are ignored
  logic full;
  assign full = &wstrb;

  always_ff @(posedge clk) begin
    if (rst) begin
      aw_have  <= 1'b0;
      bvalid   <= 1'b0;
      bid      <= '0;
      wa       <= '0;
      enable   <= 1'b0;
      base     <= '0;
      irq_en   <= '0;
      irq_stat <= '0;
      irq      <= 1'b0;
      late     <= '0;
      pending  <= 1'b0;
    end else begin
      irq_stat <= irq_stat | ev;
      irq      <= |(irq_stat & irq_en);
      if (ev_late)  late    <= late + 1'b1;
      if (ev_frame) pending <= 1'b0;

      if (awvalid && awready) begin
        aw_have <= 1'b1;
        wa      <= awaddr[5:2];
        bid     <= awid;
      end
      if (we) begin
        wa <= wa + 1'b1;
        if (wlast) begin
          aw_have <= 1'b0;
          bvalid  <= 1'b1;
        end
        if (full) case (wa)
          4'h2: enable   <= wdata[0];
          4'h4: irq_en   <= wdata[2:0];
          4'h5: irq_stat <= (irq_stat & ~wdata[2:0]) | ev;
          4'h6: begin
            base    <= {wdata[31:7], 7'd0};
            pending <= 1'b1;
          end
          default: ;
        endcase
      end
      if (bvalid && bready) bvalid <= 1'b0;
    end
  end

  // ---- Read channel ----
  logic [3:0]  ra, rcnt;
  logic        rbusy;
  logic [31:0] rmux;
  assign arready = !rbusy;
  always_comb begin
    case (ra)
      4'h0:    rmux = ID;
      4'h1:    rmux = VERSION;
      4'h2:    rmux = 32'(enable);
      4'h3:    rmux = {29'd0, busy, pending, locked};
      4'h4:    rmux = 32'(irq_en);
      4'h5:    rmux = 32'(irq_stat);
      4'h6:    rmux = base;
      4'h7:    rmux = 32'(late);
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
        ra    <= araddr[5:2];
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
