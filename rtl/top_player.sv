// Player image: processor, audio core, screen core, HDMI output. For the Arty Z7, or with
// HELLOFPGA defined for the HelloFPGA board, whose Ethernet PHY and serial port are on FPGA pins.
module top_player (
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

`ifdef HELLOFPGA
  output logic        uart_tx,
  input  logic        uart_rx,
  output logic        eth_txc, eth_tx_ctl,
  output logic [3:0]  eth_txd,
  input  logic        eth_rxc, eth_rx_ctl,
  input  logic [3:0]  eth_rxd,
  output logic        eth_mdc,
  inout  wire         eth_mdio,
  output logic [1:0]  led,
  input  logic        hdmi_tx_hpd,
`else
  output logic [3:0]  led,
  input  logic        hdmi_tx_hpdn,
`endif
  inout  wire         hdmi_tx_scl, hdmi_tx_sda,
  output logic        hdmi_tx_clk_p, hdmi_tx_clk_n,
  output logic [2:0]  hdmi_tx_d_p, hdmi_tx_d_n
);
  logic aclk, fclk_rst_n, arst;
  logic irq, irq_v, hpd;

  // GP0: registers, split between the audio core (page 0) and the screen (page 1)
  logic        s_awvalid, s_awready, s_wvalid, s_wready, s_wlast, s_bvalid, s_bready;
  logic        s_arvalid, s_arready, s_rvalid, s_rready, s_rlast;
  logic [31:0] s_awaddr, s_araddr, s_wdata, s_rdata;
  logic [11:0] s_awid, s_bid, s_arid, s_rid;
  logic [3:0]  s_wstrb, s_arlen;
  logic [1:0]       p_awvalid, p_awready, p_wvalid, p_wready, p_bvalid, p_bready;
  logic [1:0]       p_arvalid, p_arready, p_rvalid, p_rready, p_rlast;
  logic [1:0][31:0] p_rdata;
  logic [1:0][11:0] p_bid, p_rid;
  // HP0: audio buffer reads. HP2: picture reads, on another DDR controller port
  logic        m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;
  logic [31:0] m_araddr;
  logic [3:0]  m_arlen;
  logic [63:0] m_rdata;
  logic [1:0]  m_rresp;
  logic        v_arvalid, v_arready, v_rvalid, v_rready, v_rlast;
  logic [31:0] v_araddr;
  logic [3:0]  v_arlen;
  logic [63:0] v_rdata;
  logic [1:0]  v_rresp;

  logic scl_i, scl_o, scl_t, sda_i, sda_o, sda_t;
  IOBUF u_scl (.I(scl_o), .O(scl_i), .T(scl_t), .IO(hdmi_tx_scl));
  IOBUF u_sda (.I(sda_o), .O(sda_i), .T(sda_t), .IO(hdmi_tx_sda));

`ifdef HELLOFPGA
  // Ethernet: the processor's GMII to the PHY's RGMII. The PHY delays both clocks (strapped on).
  logic       clk200, gmii_txc, gmii_txen, gmii_txer, gmii_rxc, gmii_rxdv, gmii_rxer, gmii_col, gmii_crs;
  logic [7:0] gmii_txd, gmii_rxd;
  logic       mdc, mdio_o, mdio_t, mdio_i, phy_mdio_i, phy_mdio_o, phy_mdio_t;
  IOBUF u_mdio (.I(phy_mdio_o), .O(phy_mdio_i), .T(phy_mdio_t), .IO(eth_mdio));
  eth_rgmii u_rgmii (
    .clkin(clk200), .tx_reset(~fclk_rst_n), .rx_reset(~fclk_rst_n),
    .gmii_tx_clk(gmii_txc), .gmii_tx_en(gmii_txen), .gmii_tx_er(gmii_txer), .gmii_txd,
    .gmii_rx_clk(gmii_rxc), .gmii_rx_dv(gmii_rxdv), .gmii_rx_er(gmii_rxer), .gmii_rxd,
    .gmii_col, .gmii_crs, .mdio_gem_mdc(mdc), .mdio_gem_o(mdio_o), .mdio_gem_t(mdio_t), .mdio_gem_i(mdio_i),
    .rgmii_txc(eth_txc), .rgmii_tx_ctl(eth_tx_ctl), .rgmii_txd(eth_txd),
    .rgmii_rxc(eth_rxc), .rgmii_rx_ctl(eth_rx_ctl), .rgmii_rxd(eth_rxd),
    .mdio_phy_mdc(eth_mdc), .mdio_phy_i(phy_mdio_i), .mdio_phy_o(phy_mdio_o), .mdio_phy_t(phy_mdio_t));
`endif

  player_ps7 u_ps7 (
    .DDR_Addr(DDR_addr), .DDR_BankAddr(DDR_ba), .DDR_CAS_n(DDR_cas_n), .DDR_Clk_n(DDR_ck_n),
    .DDR_Clk(DDR_ck_p), .DDR_CKE(DDR_cke), .DDR_CS_n(DDR_cs_n), .DDR_DM(DDR_dm), .DDR_DQ(DDR_dq),
    .DDR_DQS_n(DDR_dqs_n), .DDR_DQS(DDR_dqs_p), .DDR_ODT(DDR_odt), .DDR_RAS_n(DDR_ras_n),
    .DDR_DRSTB(DDR_reset_n), .DDR_WEB(DDR_we_n), .DDR_VRN, .DDR_VRP, .MIO,
    .PS_CLK, .PS_PORB, .PS_SRSTB,

`ifdef HELLOFPGA
    .FCLK_CLK1(clk200), .UART0_TX(uart_tx), .UART0_RX(uart_rx),
    .ENET0_GMII_TX_CLK(gmii_txc), .ENET0_GMII_TX_EN(gmii_txen), .ENET0_GMII_TX_ER(gmii_txer),
    .ENET0_GMII_TXD(gmii_txd), .ENET0_GMII_RX_CLK(gmii_rxc), .ENET0_GMII_RX_DV(gmii_rxdv),
    .ENET0_GMII_RX_ER(gmii_rxer), .ENET0_GMII_RXD(gmii_rxd), .ENET0_GMII_COL(gmii_col),
    .ENET0_GMII_CRS(gmii_crs), .ENET0_EXT_INTIN(1'b0), .ENET0_MDIO_MDC(mdc),
    .ENET0_MDIO_O(mdio_o), .ENET0_MDIO_T(mdio_t), .ENET0_MDIO_I(mdio_i),
`else
    .USB0_VBUS_PWRFAULT(1'b0), .USB0_VBUS_PWRSELECT(), .USB0_PORT_INDCTL(),
`endif
    .FCLK_CLK0(aclk), .FCLK_RESET0_N(fclk_rst_n), .IRQ_F2P({irq_v, irq}),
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
    .S_AXI_HP0_BVALID(), .S_AXI_HP0_BREADY(1'b1), .S_AXI_HP0_BID(), .S_AXI_HP0_BRESP(),

    .S_AXI_HP2_ACLK(aclk),
    .S_AXI_HP2_ARVALID(v_arvalid), .S_AXI_HP2_ARREADY(v_arready), .S_AXI_HP2_ARADDR(v_araddr),
    .S_AXI_HP2_ARID(6'd0), .S_AXI_HP2_ARLEN(v_arlen), .S_AXI_HP2_ARSIZE(3'b011),
    .S_AXI_HP2_ARBURST(2'b01), .S_AXI_HP2_ARLOCK(2'b00), .S_AXI_HP2_ARCACHE(4'b0011),
    .S_AXI_HP2_ARPROT(3'b000), .S_AXI_HP2_ARQOS(4'd0),
    .S_AXI_HP2_RVALID(v_rvalid), .S_AXI_HP2_RREADY(v_rready), .S_AXI_HP2_RDATA(v_rdata),
    .S_AXI_HP2_RID(), .S_AXI_HP2_RLAST(v_rlast), .S_AXI_HP2_RRESP(v_rresp),
    .S_AXI_HP2_RDISSUECAP1_EN(1'b0), .S_AXI_HP2_RCOUNT(), .S_AXI_HP2_RACOUNT(),
    // write channels unused
    .S_AXI_HP2_AWVALID(1'b0), .S_AXI_HP2_AWREADY(), .S_AXI_HP2_AWADDR(32'd0), .S_AXI_HP2_AWID(6'd0),
    .S_AXI_HP2_AWLEN(4'd0), .S_AXI_HP2_AWSIZE(3'b011), .S_AXI_HP2_AWBURST(2'b01),
    .S_AXI_HP2_AWLOCK(2'b00), .S_AXI_HP2_AWCACHE(4'd0), .S_AXI_HP2_AWPROT(3'd0), .S_AXI_HP2_AWQOS(4'd0),
    .S_AXI_HP2_WVALID(1'b0), .S_AXI_HP2_WREADY(), .S_AXI_HP2_WDATA(64'd0), .S_AXI_HP2_WID(6'd0),
    .S_AXI_HP2_WSTRB(8'd0), .S_AXI_HP2_WLAST(1'b0), .S_AXI_HP2_WRISSUECAP1_EN(1'b0),
    .S_AXI_HP2_WCOUNT(), .S_AXI_HP2_WACOUNT(),
    .S_AXI_HP2_BVALID(), .S_AXI_HP2_BREADY(1'b1), .S_AXI_HP2_BID(), .S_AXI_HP2_BRESP());

  logic rst_n_s;
  cdc_sync u_rst (.clk(aclk), .d(fclk_rst_n), .q(rst_n_s));
  always_ff @(posedge aclk) arst <= ~rst_n_s;

  logic pclk, prst, locked;
  logic [2:0][9:0] tmds;
  hdmi_phy u_phy (
    .clk100(aclk), .rst_n(fclk_rst_n), .pclk, .prst, .locked, .tmds,
    .hdmi_clk_p(hdmi_tx_clk_p), .hdmi_clk_n(hdmi_tx_clk_n),
    .hdmi_d_p(hdmi_tx_d_p), .hdmi_d_n(hdmi_tx_d_n));

  axi_split u_split (
    .clk(aclk), .rst(arst),
    .awvalid(s_awvalid), .awready(s_awready), .awsel(s_awaddr[12]), .wvalid(s_wvalid), .wready(s_wready),
    .bvalid(s_bvalid), .bready(s_bready), .bid(s_bid),
    .arvalid(s_arvalid), .arready(s_arready), .arsel(s_araddr[12]),
    .rvalid(s_rvalid), .rready(s_rready), .rdata(s_rdata), .rid(s_rid), .rlast(s_rlast),
    .m_awvalid(p_awvalid), .m_awready(p_awready), .m_wvalid(p_wvalid), .m_wready(p_wready),
    .m_bvalid(p_bvalid), .m_bready(p_bready), .m_bid(p_bid),
    .m_arvalid(p_arvalid), .m_arready(p_arready), .m_rvalid(p_rvalid), .m_rready(p_rready),
    .m_rdata(p_rdata), .m_rid(p_rid), .m_rlast(p_rlast));

  logic [10:0] pix_x;
  logic [9:0]  pix_y;
  logic        pix_frame;
  logic [23:0] pix_rgb;
  roon_hdmi_core u_core (
    .aclk, .arst,
    .s_awvalid(p_awvalid[0]), .s_awready(p_awready[0]), .s_awaddr, .s_awid,
    .s_wvalid(p_wvalid[0]), .s_wready(p_wready[0]), .s_wdata, .s_wstrb, .s_wlast,
    .s_bvalid(p_bvalid[0]), .s_bready(p_bready[0]), .s_bid(p_bid[0]),
    .s_arvalid(p_arvalid[0]), .s_arready(p_arready[0]), .s_araddr, .s_arid, .s_arlen,
    .s_rvalid(p_rvalid[0]), .s_rready(p_rready[0]), .s_rdata(p_rdata[0]), .s_rid(p_rid[0]), .s_rlast(p_rlast[0]),
    .m_arvalid, .m_arready, .m_araddr, .m_arlen, .m_rvalid, .m_rready, .m_rdata, .m_rresp, .m_rlast,
    .irq, .hpd_async(hpd), .pclk, .prst, .locked,
    .pix_x, .pix_y, .pix_frame, .pix_rgb, .tmds);

  screen_core u_screen (
    .aclk, .arst,
    .s_awvalid(p_awvalid[1]), .s_awready(p_awready[1]), .s_awaddr, .s_awid,
    .s_wvalid(p_wvalid[1]), .s_wready(p_wready[1]), .s_wdata, .s_wstrb, .s_wlast,
    .s_bvalid(p_bvalid[1]), .s_bready(p_bready[1]), .s_bid(p_bid[1]),
    .s_arvalid(p_arvalid[1]), .s_arready(p_arready[1]), .s_araddr, .s_arid, .s_arlen,
    .s_rvalid(p_rvalid[1]), .s_rready(p_rready[1]), .s_rdata(p_rdata[1]), .s_rid(p_rid[1]), .s_rlast(p_rlast[1]),
    .m_arvalid(v_arvalid), .m_arready(v_arready), .m_araddr(v_araddr), .m_arlen(v_arlen),
    .m_rvalid(v_rvalid), .m_rready(v_rready), .m_rdata(v_rdata), .m_rresp(v_rresp), .m_rlast(v_rlast),
    .irq(irq_v), .pclk, .prst, .locked, .pix_x, .pix_y, .pix_frame, .pix_rgb);

  // Arty: heartbeats for both clocks, receiver detected, clocks locked
  logic [26:0] hb_a;
  logic [25:0] hb_p;
  always_ff @(posedge aclk) hb_a <= hb_a + 1'b1;
  always_ff @(posedge pclk) hb_p <= hb_p + 1'b1;
`ifdef HELLOFPGA
  assign hpd = hdmi_tx_hpd;
  assign led = {hpd, hb_p[25]};
`else
  assign hpd = ~hdmi_tx_hpdn;
  assign led = {hb_a[26], hb_p[25], hpd, locked};
`endif
endmodule
