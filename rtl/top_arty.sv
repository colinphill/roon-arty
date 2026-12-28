// Arty Z7-20 player image: PS7, register and DMA core, HDMI output.
module top_arty (
  inout  wire  [14:0] DDR_addr,
  inout  wire  [2:0]  DDR_ba,
  inout  wire         DDR_cas_n, DDR_ck_n, DDR_ck_p, DDR_cke, DDR_cs_n,
  inout  wire  [3:0]  DDR_dm,
  inout  wire  [31:0] DDR_dq,
  inout  wire  [3:0]  DDR_dqs_n, DDR_dqs_p,
  inout  wire         DDR_odt, DDR_ras_n, DDR_reset_n, DDR_we_n,
  inout  wire         DDR_VRN, DDR_VRP,
  inout  wire  [53:0] MIO,
  inout  wire         PS_CLK, PS_PORB, PS_SRSTB,

  input  logic        clk125,
  output logic [3:0]  led,
  inout  wire         hdmi_tx_scl, hdmi_tx_sda,
  input  logic        hdmi_tx_hpdn,
  output logic        hdmi_tx_clk_p, hdmi_tx_clk_n,
  output logic [2:0]  hdmi_tx_d_p, hdmi_tx_d_n
);
  logic aclk, fclk_rst_n, arst;
  logic irq;

  // GP0: registers
  logic        s_awvalid, s_awready, s_wvalid, s_wready, s_wlast, s_bvalid, s_bready;
  logic        s_arvalid, s_arready, s_rvalid, s_rready, s_rlast;
  logic [31:0] s_awaddr, s_araddr, s_wdata, s_rdata;
  logic [11:0] s_awid, s_bid, s_arid, s_rid;
  logic [3:0]  s_wstrb, s_arlen;
  // HP0: audio buffer reads
  logic        m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;
  logic [31:0] m_araddr;
  logic [3:0]  m_arlen;
  logic [63:0] m_rdata;
  logic [1:0]  m_rresp;

  logic scl_i, scl_o, scl_t, sda_i, sda_o, sda_t;
  IOBUF u_scl (.I(scl_o), .O(scl_i), .T(scl_t), .IO(hdmi_tx_scl));
  IOBUF u_sda (.I(sda_o), .O(sda_i), .T(sda_t), .IO(hdmi_tx_sda));

  arty_ps7 u_ps7 (
    .DDR_Addr(DDR_addr), .DDR_BankAddr(DDR_ba), .DDR_CAS_n(DDR_cas_n), .DDR_Clk_n(DDR_ck_n),
    .DDR_Clk(DDR_ck_p), .DDR_CKE(DDR_cke), .DDR_CS_n(DDR_cs_n), .DDR_DM(DDR_dm), .DDR_DQ(DDR_dq),
    .DDR_DQS_n(DDR_dqs_n), .DDR_DQS(DDR_dqs_p), .DDR_ODT(DDR_odt), .DDR_RAS_n(DDR_ras_n),
    .DDR_DRSTB(DDR_reset_n), .DDR_WEB(DDR_we_n), .DDR_VRN, .DDR_VRP, .MIO,
    .PS_CLK, .PS_PORB, .PS_SRSTB,

    .USB0_VBUS_PWRFAULT(1'b0), .USB0_VBUS_PWRSELECT(), .USB0_PORT_INDCTL(),
    .FCLK_CLK0(aclk), .FCLK_RESET0_N(fclk_rst_n), .IRQ_F2P(irq),
    .I2C0_SCL_I(scl_i), .I2C0_SCL_O(scl_o), .I2C0_SCL_T(scl_t),
    .I2C0_SDA_I(sda_i), .I2C0_SDA_O(sda_o), .I2C0_SDA_T(sda_t),

    .M_AXI_GP0_ACLK(aclk),
    .M_AXI_GP0_AWVALID(s_awvalid), .M_AXI_GP0_AWREADY(s_awready), .M_AXI_GP0_AWADDR(s_awaddr),
    .M_AXI_GP0_AWID(s_awid), .M_AXI_GP0_AWLEN(), .M_AXI_GP0_AWSIZE(), .M_AXI_GP0_AWBURST(),
    .M_AXI_GP0_AWLOCK(), .M_AXI_GP0_AWCACHE(), .M_AXI_GP0_AWPROT(), .M_AXI_GP0_AWQOS(),
    .M_AXI_GP0_WVALID(s_wvalid), .M_AXI_GP0_WREADY(s_wready), .M_AXI_GP0_WDATA(s_wdata),
    .M_AXI_GP0_WSTRB(s_wstrb), .M_AXI_GP0_WLAST(s_wlast), .M_AXI_GP0_WID(),
    .M_AXI_GP0_BVALID(s_bvalid), .M_AXI_GP0_BREADY(s_bready), .M_AXI_GP0_BID(s_bid),
    .M_AXI_GP0_BRESP(2'b00),
    .M_AXI_GP0_ARVALID(s_arvalid), .M_AXI_GP0_ARREADY(s_arready), .M_AXI_GP0_ARADDR(s_araddr),
    .M_AXI_GP0_ARID(s_arid), .M_AXI_GP0_ARLEN(s_arlen), .M_AXI_GP0_ARSIZE(), .M_AXI_GP0_ARBURST(),
    .M_AXI_GP0_ARLOCK(), .M_AXI_GP0_ARCACHE(), .M_AXI_GP0_ARPROT(), .M_AXI_GP0_ARQOS(),
    .M_AXI_GP0_RVALID(s_rvalid), .M_AXI_GP0_RREADY(s_rready), .M_AXI_GP0_RDATA(s_rdata),
    .M_AXI_GP0_RID(s_rid), .M_AXI_GP0_RLAST(s_rlast), .M_AXI_GP0_RRESP(2'b00),

    .S_AXI_HP0_ACLK(aclk),
    .S_AXI_HP0_ARVALID(m_arvalid), .S_AXI_HP0_ARREADY(m_arready), .S_AXI_HP0_ARADDR(m_araddr),
    .S_AXI_HP0_ARID(6'd0), .S_AXI_HP0_ARLEN(m_arlen), .S_AXI_HP0_ARSIZE(3'b011),
    .S_AXI_HP0_ARBURST(2'b01), .S_AXI_HP0_ARLOCK(2'b00), .S_AXI_HP0_ARCACHE(4'b0011),
    .S_AXI_HP0_ARPROT(3'b000), .S_AXI_HP0_ARQOS(4'd0),
    .S_AXI_HP0_RVALID(m_rvalid), .S_AXI_HP0_RREADY(m_rready), .S_AXI_HP0_RDATA(m_rdata),
    .S_AXI_HP0_RID(), .S_AXI_HP0_RLAST(m_rlast), .S_AXI_HP0_RRESP(m_rresp),
    .S_AXI_HP0_RDISSUECAP1_EN(1'b0), .S_AXI_HP0_RCOUNT(), .S_AXI_HP0_RACOUNT(),
    // write channels unused
    .S_AXI_HP0_AWVALID(1'b0), .S_AXI_HP0_AWREADY(), .S_AXI_HP0_AWADDR(32'd0), .S_AXI_HP0_AWID(6'd0),
    .S_AXI_HP0_AWLEN(4'd0), .S_AXI_HP0_AWSIZE(3'b011), .S_AXI_HP0_AWBURST(2'b01),
    .S_AXI_HP0_AWLOCK(2'b00), .S_AXI_HP0_AWCACHE(4'd0), .S_AXI_HP0_AWPROT(3'd0), .S_AXI_HP0_AWQOS(4'd0),
    .S_AXI_HP0_WVALID(1'b0), .S_AXI_HP0_WREADY(), .S_AXI_HP0_WDATA(64'd0), .S_AXI_HP0_WID(6'd0),
    .S_AXI_HP0_WSTRB(8'd0), .S_AXI_HP0_WLAST(1'b0), .S_AXI_HP0_WRISSUECAP1_EN(1'b0),
    .S_AXI_HP0_WCOUNT(), .S_AXI_HP0_WACOUNT(),
    .S_AXI_HP0_BVALID(), .S_AXI_HP0_BREADY(1'b1), .S_AXI_HP0_BID(), .S_AXI_HP0_BRESP());

  logic rst_n_s;
  cdc_sync u_rst (.clk(aclk), .d(fclk_rst_n), .q(rst_n_s));
  always_ff @(posedge aclk) arst <= ~rst_n_s;

  logic pclk, prst, locked;
  logic [2:0][9:0] tmds;
  hdmi_phy u_phy (
    .clk125, .pclk, .prst, .locked, .tmds, .hdmi_clk_p(hdmi_tx_clk_p), .hdmi_clk_n(hdmi_tx_clk_n),
    .hdmi_d_p(hdmi_tx_d_p), .hdmi_d_n(hdmi_tx_d_n));

  // The picture is black for now. A now-playing screen plugs in here.
  roon_hdmi_core u_core (
    .aclk, .arst, .*, .hpd_async(~hdmi_tx_hpdn),
    .pix_x(), .pix_y(), .pix_frame(), .pix_rgb(24'h000000));

  // Heartbeats for both clocks, receiver detected, clocks locked
  logic [26:0] hb_a;
  logic [25:0] hb_p;
  always_ff @(posedge aclk) hb_a <= hb_a + 1'b1;
  always_ff @(posedge pclk) hb_p <= hb_p + 1'b1;
  assign led = {hb_a[26], hb_p[25], ~hdmi_tx_hpdn, locked};
endmodule
