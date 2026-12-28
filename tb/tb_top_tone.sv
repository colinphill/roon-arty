// Pin-level test of the stand-alone image with real MMCM, PLL and OSERDES
// models. Recovers characters from the differential pins, then checks pitch and
// format. The button is forced past its debounce to reach each format.
`timescale 1ns/1ps
module tb_top_tone;
  import hdmi_codes_pkg::*;
  logic clk125 = 0;
  always #4 clk125 = ~clk125;
  logic [3:0] led;
  logic l4, l5, cp, cn;
  logic [2:0] dp, dn;
  top_tone dut (.clk125, .btn0(1'b0), .sw0(1'b0), .hdmi_tx_hpdn(1'b0), .led, .led4_g(l4), .led5_b(l5),
                .hdmi_tx_clk_p(cp), .hdmi_tx_clk_n(cn), .hdmi_tx_d_p(dp), .hdmi_tx_d_n(dn));

  int errors = 0;
  function void fail(string s); errors++; if (errors < 30) $display("ERROR %0t: %s", $time, s); endfunction

  // Bit sampler: bit clock rebuilt from the measured TMDS clock period
  realtime t0, tclk = 0;
  logic [2:0][29:0] sh = '0;
  logic [2:0][9:0]  ch;
  int   phase = 0, bitn = 0, run = 0;
  logic aligned = 0, cclk = 0;
  always @(posedge cp) begin tclk = $realtime - t0; t0 = $realtime; end
  initial begin
    wait (l4); repeat (50) @(posedge cp);
    if (tclk < 13.46 || tclk > 13.475) fail($sformatf("TMDS clock period %0.4f ns", tclk));
    // The first clock edge marks a character boundary because the clock lane
    // uses the same serialiser as the data lanes.
    forever begin
      @(posedge cp);
      for (int i = 0; i < 10; i++) begin
        #(i == 0 ? tclk/20 : tclk/10);
        for (int k = 0; k < 3; k++) begin
          ch[k][i] = dp[k];
          if (dp[k] !== ~dn[k]) fail("differential pair");
        end
      end
      cclk = 1; #0.2 cclk = 0;
      aligned = 1;
    end
  end
  hdmi_sink sink (.clk(cclk), .en(aligned), .tmds(ch));

  // Count tone zero crossings per channel (DSD: low-pass by summing bits)
  bit     want_dsd; int want_ch;
  int     n [8], zc [8], n_pkt, acc [8]; bit sgn [8];
  bit     chk = 0;
  always @(posedge cclk) while (sink.pkts.size() > 0) begin
    automatic rx_pkt_t p = sink.pkts.pop_front();
    if (chk && (p.hb[0] == 2 || p.hb[0] == 7)) begin
      n_pkt++;
      if ((p.hb[0] == 7) != want_dsd) fail("wrong packet type");
      for (int s = 0; s < want_ch; s++) begin
        logic [55:0] sb;
        int v;
        for (int k = 0; k < 7; k++) sb[8*k +: 8] = p.pb[7*(s/2) + k];
        if (want_dsd) v = 2*$countones(s%2 ? {sb[55:52], sb[47:24]} : {sb[51:48], sb[23:0]}) - 28;
        else          v = $signed(s%2 ? sb[47:24] : sb[23:0]) >>> 12;
        if (want_dsd) begin acc[s] += 16*v - (acc[s] >>> 4); v = acc[s]; end
        if (sgn[s] ? v > 40 : v < -40) begin sgn[s] = !sgn[s]; zc[s]++; end
      end
    end
  end

  logic [2:0] sel_f;
  task automatic try_fmt(input int sel, input bit dsd, input int nch, input int fs, input real ms);
    real tone [8] = '{300, 400, 500, 600, 750, 900, 1100, 1300};
    int  map [8];
    real f, w, base;
    map = nch == 2 ? '{0,1,0,0,0,0,0,0} : nch == 6 ? '{0,1,5,4,2,3,0,0} : '{0,1,5,4,6,7,2,3};
    sel_f = 3'(sel); force dut.sel = sel_f; force dut.gap = '0; #20us; release dut.gap; force dut.gap = 22'h3FFFF0; #100ns; release dut.gap;
    #200us; want_dsd = dsd; want_ch = nch; n_pkt = 0;
    foreach (zc[s]) begin zc[s] = 0; acc[s] = 0; sgn[s] = 0; end
    chk = 1; #(ms*1ms); chk = 0;
    base = (dsd ? 2822400.0/28 : fs) * ms / 1000;
    if (n_pkt < base - 6 || n_pkt > base + 6) fail($sformatf("fmt %0d: %0d packets, want %0.1f", sel, n_pkt, base));
    for (int s = 0; s < nch; s++) begin
      f = zc[s] / (2 * ms / 1000);
      w = tone[map[s]] * ((fs % 48000 == 0) ? 1.0 : 44.1/48);
      if (f < w - 130 || f > w + 130) fail($sformatf("fmt %0d slot %0d: %0.0f Hz, want %0.0f", sel, s, f, w));
      $write("%0.0f/%0.0f ", f, w);
    end
    $display("<- fmt %0d (%s %0d ch %0d) Hz got/want, errors %0d", sel, dsd ? "DSD" : "PCM", nch, fs, errors + sink.errors);
  endtask

  initial begin
    wait (aligned); #100us;
    // The vendor's encrypted OSERDES model is slow, so windows are short here;
    // tb_core covers whole frames and every format.
    try_fmt(7, 1, 6, 44100, 5);
    try_fmt(5, 0, 8, 192000, 5);
    $display("%0d lines. %s", sink.n_lines, errors + sink.errors == 0 ? "TEST PASSED" : "TEST FAILED");
    $finish;
  end
endmodule
