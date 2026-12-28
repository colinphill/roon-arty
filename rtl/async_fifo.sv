// Dual-clock FIFO with Gray-coded pointers and first-word fall-through output.
// Reset both sides together and hold until both clocks have seen it.
module async_fifo #(
  parameter int WIDTH = 64,
  parameter int AW    = 10
) (
  input  logic             wclk,
  input  logic             wrst,
  input  logic             wen,
  input  logic [WIDTH-1:0] wdata,
  output logic [AW:0]      wlevel,     // entries in use, never under-reported

  input  logic             rclk,
  input  logic             rrst,
  output logic             rvalid,
  output logic [WIDTH-1:0] rdata,
  input  logic             rready
);
  (* ram_style = "block" *) logic [WIDTH-1:0] mem [2**AW];

  function automatic logic [AW:0] b2g(input logic [AW:0] b);
    return b ^ (b >> 1);
  endfunction
  function automatic logic [AW:0] g2b(input logic [AW:0] g);
    logic [AW:0] b;
    b[AW] = g[AW];
    for (int i = AW-1; i >= 0; i--) b[i] = b[i+1] ^ g[i];
    return b;
  endfunction

  logic [AW:0] wbin = '0, wgray = '0, rbin = '0, rgray = '0;
  logic [AW:0] wgray_r, rgray_w;

  // Write side
  always_ff @(posedge wclk) begin
    if (wen) mem[wbin[AW-1:0]] <= wdata;
  end
  always_ff @(posedge wclk) begin
    if (wrst) begin
      wbin   <= '0;
      wgray  <= '0;
      wlevel <= '0;
    end else begin
      wbin   <= wbin + (AW+1)'(wen);
      wgray  <= b2g(wbin + (AW+1)'(wen));
      wlevel <= wbin + (AW+1)'(wen) - g2b(rgray_w);
    end
  end
  cdc_sync #(.WIDTH(AW+1)) u_r2w (.clk(wclk), .d(rgray), .q(rgray_w));

  // Read side: the memory output register doubles as the output word.
  logic mem_has, fetch;
  cdc_sync #(.WIDTH(AW+1)) u_w2r (.clk(rclk), .d(wgray), .q(wgray_r));
  assign mem_has = (rgray != wgray_r);
  assign fetch   = mem_has && (!rvalid || rready);

  always_ff @(posedge rclk) begin
    if (fetch) rdata <= mem[rbin[AW-1:0]];
  end
  always_ff @(posedge rclk) begin
    if (rrst) begin
      rbin   <= '0;
      rgray  <= '0;
      rvalid <= 1'b0;
    end else begin
      if (fetch) begin
        rbin  <= rbin + 1'b1;
        rgray <= b2g(rbin + 1'b1);
      end
      if (fetch)       rvalid <= 1'b1;
      else if (rready) rvalid <= 1'b0;
    end
  end
endmodule
