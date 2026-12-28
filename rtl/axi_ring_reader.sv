// AXI3 read master that streams a circular buffer into the audio FIFO.
//
// 16-beat, 128-byte bursts, one outstanding. base, size and period must be
// multiples of 128 bytes and base must be 4 KB aligned. pos is the offset of
// the next byte to fetch: everything before it is safe for software to rewrite.
module axi_ring_reader #(
  parameter int AW = 10          // FIFO address width
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        run,       // dropping run stops after the current burst
  input  logic        clear,     // zero the position; use only while idle
  input  logic [31:0] base,
  input  logic [23:0] size,
  input  logic [23:0] period,
  output logic [23:0] pos,
  output logic        period_irq,
  output logic        bus_error,
  output logic        busy,

  // FIFO write port, 64-bit words
  input  logic [AW:0] fifo_level,
  input  logic [AW:0] fifo_target,   // fetch whenever the level is below this
  output logic        fifo_wen,
  output logic [63:0] fifo_wdata,

  // AXI3 read channels
  output logic        arvalid,
  input  logic        arready,
  output logic [31:0] araddr,
  output logic [3:0]  arlen,
  input  logic        rvalid,
  output logic        rready,
  input  logic [63:0] rdata,
  input  logic [1:0]  rresp,
  input  logic        rlast
);
  localparam int BEATS = 16;
  localparam int BYTES = BEATS * 8;

  typedef enum logic [1:0] {R_IDLE, R_ADDR, R_DATA, R_SETTLE} state_e;
  state_e      state;
  logic [23:0] pcnt;
  logic [1:0]  settle;
  logic        room;

  assign arlen      = 4'(BEATS - 1);
  assign rready     = (state == R_DATA);
  assign fifo_wen   = rvalid && rready;
  assign fifo_wdata = rdata;
  assign busy       = (state != R_IDLE);
  assign room       = (fifo_level < fifo_target) && (fifo_level <= (AW+1)'(2**AW - BEATS));

  always_ff @(posedge clk) begin
    period_irq <= 1'b0;
    bus_error  <= 1'b0;
    if (rst) begin
      state   <= R_IDLE;
      arvalid <= 1'b0;
      araddr  <= '0;
      pos     <= '0;
      pcnt    <= '0;
      settle  <= '0;
    end else begin
      unique case (state)
        R_IDLE: begin
          if (clear) begin
            pos  <= '0;
            pcnt <= '0;
          end else if (run && room) begin
            araddr  <= base + 32'(pos);
            arvalid <= 1'b1;
            state   <= R_ADDR;
          end
        end
        R_ADDR:
          if (arready) begin
            arvalid <= 1'b0;
            state   <= R_DATA;
          end
        R_DATA:
          if (rvalid) begin
            bus_error <= rresp[1];
            if (rlast) begin
              state  <= R_SETTLE;
              settle <= '0;
              pos    <= (pos + 24'(BYTES) >= size) ? '0 : pos + 24'(BYTES);
              if (pcnt + 24'(BYTES) >= period) begin
                pcnt       <= '0;
                period_irq <= 1'b1;
              end else begin
                pcnt <= pcnt + 24'(BYTES);
              end
            end
          end
        R_SETTLE: begin           // let fifo_level catch up with the last beats
          settle <= settle + 1'b1;
          if (settle == 3) state <= R_IDLE;
        end
      endcase
    end
  end
endmodule
