// Decides what every pixel period carries: video, control, or a data island.
// One island per line, starting 4 pixels after active video ends, holding as
// many queued packets as are ready (1 to MAX_PACKETS).
//
// With 10 packets the island ends at x = 1616, leaving exactly the 32 control
// characters that make an Extended Control Period (Table 5-4) on every line.
module packet_scheduler
  import hdmi_pkg::*;
#(
  parameter int MAX_PACKETS = 10
) (
  input  logic        clk,
  input  logic        rst,

  input  logic [10:0] x,
  input  logic [9:0]  y,
  input  logic        de,
  input  logic        hsync,
  input  logic        vsync,

  input  logic        pkt_valid,
  input  packet_t     pkt,
  output logic        pkt_take,

  // Registered, one clock behind the raster inputs
  output period_e         period,
  output logic [2:0][1:0] ctrl,
  output logic [2:0][3:0] nibble
);
  typedef enum logic [2:0] {S_IDLE, S_PRE, S_GUARD0, S_PKT, S_GUARD1} state_e;
  state_e     state;
  logic [4:0] cnt;
  logic [3:0] npkt;
  logic       more;

  localparam int ISLAND_START = H_ACTIVE + 4;
  localparam int VPRE_START   = H_TOTAL - 10;
  localparam int VGB_START    = H_TOTAL - 2;

  assign more     = pkt_valid && (npkt < MAX_PACKETS);
  assign pkt_take = (state == S_GUARD0 && cnt == 1) ||
                    (state == S_PKT && cnt == 31 && more);

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= S_IDLE;
      cnt   <= '0;
      npkt  <= '0;
    end else begin
      cnt <= cnt + 1'b1;
      unique case (state)
        S_IDLE:
          if (x == ISLAND_START-1 && pkt_valid) begin
            state <= S_PRE;
            cnt   <= '0;
          end
        S_PRE:
          if (cnt == 7) begin
            state <= S_GUARD0;
            cnt   <= '0;
          end
        S_GUARD0:
          if (cnt == 1) begin
            state <= S_PKT;
            cnt   <= '0;
            npkt  <= 4'd1;
          end
        S_PKT:
          if (cnt == 31) begin
            cnt <= '0;
            if (more) npkt <= npkt + 1'b1;
            else      state <= S_GUARD1;
          end
        S_GUARD1:
          if (cnt == 1) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end

  // Packet shifter: 1 header bit and 2 bits of each subpacket per pixel, with
  // the check bits generated on the fly.
  logic [23:0]      hb;
  logic [3:0][55:0] sb;
  logic [7:0]       hecc;
  logic [3:0][7:0]  secc;
  logic             hbit;
  logic [3:0]       even, odd;

  assign hbit = (cnt < 24) ? hb[0] : hecc[0];
  for (genvar i = 0; i < 4; i++) begin : g_sub
    assign even[i] = (cnt < 28) ? sb[i][0] : secc[i][0];
    assign odd[i]  = (cnt < 28) ? sb[i][1] : secc[i][1];
  end

  always_ff @(posedge clk) begin
    if (pkt_take) begin
      hb   <= pkt.hb;
      sb   <= pkt.sb;
      hecc <= '0;
      secc <= '0;
    end else begin
      hb   <= hb >> 1;
      hecc <= (cnt < 24) ? ecc_step(hecc, hb[0]) : hecc >> 1;
      for (int i = 0; i < 4; i++) begin
        sb[i]   <= sb[i] >> 2;
        secc[i] <= (cnt < 28) ? ecc_step(ecc_step(secc[i], sb[i][0]), sb[i][1])
                              : secc[i] >> 2;
      end
    end
  end

  logic next_line_active, vpre, vgb;
  assign next_line_active = (y == V_TOTAL-1) || (y < V_ACTIVE-1);
  assign vpre = next_line_active && (x >= VPRE_START) && (x < VGB_START);
  assign vgb  = next_line_active && (x >= VGB_START);

  always_ff @(posedge clk) begin
    if (rst) begin
      period <= P_CTRL;
      ctrl   <= '0;
      nibble <= '0;
    end else begin
      ctrl[0] <= {vsync, hsync};
      ctrl[1] <= {1'b0, vpre || state == S_PRE};   // {CTL1, CTL0}
      ctrl[2] <= {1'b0, state == S_PRE};           // {CTL3, CTL2}
      nibble  <= {odd, even, {!(npkt == 1 && cnt == 0), hbit, vsync, hsync}};
      period  <= P_CTRL;
      if (de)       period <= P_VIDEO;
      else if (vgb) period <= P_VGUARD;
      else if (state == S_PKT) period <= P_TERC4;
      else if (state == S_GUARD0 || state == S_GUARD1) begin
        period    <= P_DGUARD;
        nibble[0] <= {2'b11, vsync, hsync};
      end
    end
  end
endmodule
