// 720p60 raster counters. x = 0, y = 0 is the first active pixel.
module video_timing
  import hdmi_pkg::*;
(
  input  logic        clk,
  input  logic        rst,
  output logic [10:0] x,
  output logic [9:0]  y,
  output logic        de,
  output logic        hsync,
  output logic        vsync,
  output logic        frame_start   // one pulse per frame, at the start of blanking
);
  logic [10:0] x_n;
  logic [9:0]  y_n;
  localparam int HS0 = H_ACTIVE + H_FRONT;
  localparam int VS0 = V_ACTIVE + V_FRONT;

  always_comb begin
    x_n = x + 1'b1;
    y_n = y;
    if (x == H_TOTAL-1) begin
      x_n = '0;
      y_n = (y == V_TOTAL-1) ? '0 : y + 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      x           <= '0;
      y           <= 10'(V_ACTIVE);
      de          <= 1'b0;
      hsync       <= 1'b0;
      vsync       <= 1'b0;
      frame_start <= 1'b0;
    end else begin
      x           <= x_n;
      y           <= y_n;
      de          <= (x_n < H_ACTIVE) && (y_n < V_ACTIVE);
      hsync       <= (x_n >= HS0) && (x_n < HS0 + H_SYNC);
      // vsync changes on the leading edge of hsync
      if (x_n == HS0) vsync <= (y_n >= VS0) && (y_n < VS0 + V_SYNC);
      frame_start <= (x_n == 0) && (y_n == V_ACTIVE);
    end
  end
endmodule
