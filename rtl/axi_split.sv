// Routes one AXI3 register port to two slaves by address bit 12: slave 0 at
// offset 0x0000, slave 1 at 0x1000. One transaction at a time per direction.
module axi_split (
  input  logic              clk,
  input  logic              rst,

  input  logic              awvalid,
  output logic              awready,
  input  logic              awsel,      // address bit 12
  input  logic              wvalid,
  output logic              wready,
  output logic              bvalid,
  input  logic              bready,
  output logic [11:0]       bid,
  input  logic              arvalid,
  output logic              arready,
  input  logic              arsel,
  output logic              rvalid,
  input  logic              rready,
  output logic [31:0]       rdata,
  output logic [11:0]       rid,
  output logic              rlast,

  output logic [1:0]        m_awvalid,
  input  logic [1:0]        m_awready,
  output logic [1:0]        m_wvalid,
  input  logic [1:0]        m_wready,
  input  logic [1:0]        m_bvalid,
  output logic [1:0]        m_bready,
  input  logic [1:0][11:0]  m_bid,
  output logic [1:0]        m_arvalid,
  input  logic [1:0]        m_arready,
  input  logic [1:0]        m_rvalid,
  output logic [1:0]        m_rready,
  input  logic [1:0][31:0]  m_rdata,
  input  logic [1:0][11:0]  m_rid,
  input  logic [1:0]        m_rlast
);
  logic w_busy, w_sel, r_busy, r_sel;

  always_comb begin
    m_awvalid = '0;
    m_wvalid  = '0;
    m_bready  = '0;
    m_arvalid = '0;
    m_rready  = '0;
    m_awvalid[awsel] = awvalid && !w_busy;
    m_wvalid[w_sel]  = wvalid && w_busy;
    m_bready[w_sel]  = bready && w_busy;
    m_arvalid[arsel] = arvalid && !r_busy;
    m_rready[r_sel]  = rready && r_busy;
  end
  assign awready = m_awready[awsel] && !w_busy;
  assign wready  = m_wready[w_sel] && w_busy;
  assign bvalid  = m_bvalid[w_sel] && w_busy;
  assign bid     = m_bid[w_sel];
  assign arready = m_arready[arsel] && !r_busy;
  assign rvalid  = m_rvalid[r_sel] && r_busy;
  assign rdata   = m_rdata[r_sel];
  assign rid     = m_rid[r_sel];
  assign rlast   = m_rlast[r_sel];

  always_ff @(posedge clk) begin
    if (rst) begin
      w_busy <= 1'b0;
      w_sel  <= 1'b0;
      r_busy <= 1'b0;
      r_sel  <= 1'b0;
    end else begin
      if (awvalid && awready) begin
        w_busy <= 1'b1;
        w_sel  <= awsel;
      end else if (bvalid && bready) begin
        w_busy <= 1'b0;
      end
      if (arvalid && arready) begin
        r_busy <= 1'b1;
        r_sel  <= arsel;
      end else if (rvalid && rready && rlast) begin
        r_busy <= 1'b0;
      end
    end
  end
endmodule
