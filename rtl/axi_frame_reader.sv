// AXI3 read master that fetches one picture per video frame into a FIFO.
//
// 16-beat, 128-byte bursts with several in flight. Each new_frame pulse
// abandons whatever is left of the old picture, empties the FIFO, takes up
// base and starts again, so no fault lasts longer than a frame.
module axi_frame_reader #(
  parameter int AW          = 11,           // FIFO address width, 64-bit words
  parameter int FRAME_BYTES = 1280*720*4,   // multiple of 128
  parameter int IN_FLIGHT   = 4
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        enable,
  input  logic [31:0] base,          // 128-byte aligned
  input  logic        new_frame,
  output logic        started,       // pulse: base taken up, old picture released
  output logic        showing,       // pixels are expected this frame
  output logic        bus_error,
  output logic        busy,

  output logic        flush,         // hold the FIFO in reset
  input  logic        flush_ack,     // the read side has seen flush
  input  logic [AW:0] fifo_level,
  output logic        fifo_wen,
  output logic [63:0] fifo_wdata,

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
  localparam int BEATS  = 16;
  localparam int BYTES  = BEATS * 8;
  localparam int BURSTS = FRAME_BYTES / BYTES;

  typedef enum logic [2:0] {F_IDLE, F_DRAIN, F_FLUSH, F_START, F_FETCH} state_e;
  state_e                          state;
  logic [$clog2(BURSTS+1)-1:0]     left;       // bursts still to request
  logic [$clog2(IN_FLIGHT+1)-1:0]  flight;     // bursts requested, not finished
  logic                            frame_req;
  logic                            ar_go, r_end, room;

  assign arlen      = 4'(BEATS - 1);
  assign rready     = 1'b1;                    // space is reserved before asking
  assign fifo_wen   = rvalid && (state == F_FETCH);
  assign fifo_wdata = rdata;
  assign ar_go      = arvalid && arready;
  assign r_end      = rvalid && rlast;
  assign busy       = arvalid || (flight != 0);
  // Count every burst in flight as if none of it had arrived, plus the next one
  assign room       = int'(fifo_level) + (int'(flight) + 1) * BEATS <= 2**AW - 4;

  always_ff @(posedge clk) begin
    started   <= 1'b0;
    bus_error <= rvalid && rresp[1];
    if (rst) begin
      state     <= F_IDLE;
      left      <= '0;
      flight    <= '0;
      frame_req <= 1'b0;
      arvalid   <= 1'b0;
      araddr    <= '0;
      flush     <= 1'b1;
      showing   <= 1'b0;
    end else begin
      flight <= flight + $bits(flight)'(ar_go) - $bits(flight)'(r_end);
      if (ar_go) arvalid <= 1'b0;
      if (new_frame) frame_req <= 1'b1;

      unique case (state)
        F_IDLE:                                // FIFO held empty
          if (frame_req) state <= F_DRAIN;
        F_DRAIN:                               // finish what was requested
          if (!busy) begin
            flush <= 1'b1;
            state <= F_FLUSH;
          end
        F_FLUSH:
          if (flush_ack) begin
            state <= frame_req ? F_START : F_IDLE;
          end
        F_START: begin
          frame_req <= new_frame;
          started   <= 1'b1;
          araddr    <= base;
          left      <= $bits(left)'(BURSTS);
          if (enable) begin
            flush <= 1'b0;
            state <= F_FETCH;
          end else begin
            state <= F_IDLE;
          end
        end
        F_FETCH: begin
          // The FIFO is out of reset on both sides once flush_ack has dropped
          if (frame_req || !enable) begin
            if (!flush_ack) state <= F_DRAIN;
          end else if (!flush_ack && !arvalid && left != 0 && room && flight < $bits(flight)'(IN_FLIGHT)) begin
            arvalid <= 1'b1;
            left    <= left - 1'b1;
          end
          if (ar_go) araddr <= araddr + 32'(BYTES);
        end
        default: state <= F_IDLE;
      endcase
      if (new_frame) showing <= enable;
      if (!enable)   showing <= 1'b0;
    end
  end
endmodule
