// The pacer must give exactly N ticks in every modulus-long window, and clock
// regeneration ticks exactly CTS clocks apart. That makes the audio rate exact.
`timescale 1ns/1ps
module tb_pacer;
  logic clk = 0, en = 0, tick, acr;
  logic [19:0] n = 0, cts = 1;
  logic [23:0] modulus = 1;
  always #1 clk = ~clk;
  audio_pacer dut (.clk, .en, .n, .cts, .modulus, .tick, .acr_tick(acr));

  int errors = 0, ticks = 0, acrs = 0, last = -1, cyc = 0, gmin, gmax, lastt;
  always @(posedge clk) if (en) begin
    cyc++;
    if (tick) begin
      ticks++;
      if (lastt >= 0) begin
        if (cyc - lastt < gmin) gmin = cyc - lastt;
        if (cyc - lastt > gmax) gmax = cyc - lastt;
      end
      lastt = cyc;
    end
    if (acr) begin
      acrs++;
      if (last >= 0 && cyc - last != cts) errors++;
      last = cyc;
    end
  end

  task automatic go(input int fs, input bit dsd);
    automatic bit is48 = fs % 48000 == 0;
    n = (is48 ? 6144 : 6272) * (fs / (is48 ? 48000 : 44100));
    cts = is48 ? 74250 : 82500;
    modulus = cts * (dsd ? 56 : 128);
    @(negedge clk); en = 1; ticks = 0; acrs = 0; last = -1; cyc = 0; lastt = -1; gmin = 1 << 30; gmax = 0;
    repeat (modulus + 1) @(negedge clk);
    if (ticks != n || gmax - gmin > 1) errors++;
    // n ticks in modulus clocks of 74.25 MHz
    $display("fs %0d dsd %0d: %0d ticks (want %0d), spacing %0d..%0d clocks, rate %0.3f Hz, errors %0d",
             fs, dsd, ticks, n, gmin, gmax, 74.25e6 * ticks / modulus, errors);
    en = 0; repeat (4) @(negedge clk);
  endtask

  initial begin
    repeat (4) @(negedge clk);
    go(44100, 0); go(48000, 0); go(88200, 0); go(96000, 0); go(176400, 0); go(192000, 0);
    go(44100, 1);
    $display("%s", errors == 0 ? "TEST PASSED" : "TEST FAILED");
    $finish;
  end
endmodule
