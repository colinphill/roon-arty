// One TMDS channel encoder. Two clocks of latency in every mode.
module tmds_encoder
  import hdmi_pkg::*;
#(
  parameter int CHANNEL = 0
) (
  input  logic       clk,
  input  logic       rst,
  input  period_e    period,
  input  logic [7:0] video,
  input  logic [1:0] ctrl,    // {D1, D0}
  input  logic [3:0] nibble,  // TERC4 input; also used by channel 0 guard bands
  output logic [9:0] tmds
);
  localparam logic [9:0] VGUARD = (CHANNEL == 1) ? 10'b0100110011 : 10'b1011001100;

  function automatic logic [9:0] terc4(input logic [3:0] d);
    unique case (d)
      4'h0: return 10'b1010011100;
      4'h1: return 10'b1001100011;
      4'h2: return 10'b1011100100;
      4'h3: return 10'b1011100010;
      4'h4: return 10'b0101110001;
      4'h5: return 10'b0100011110;
      4'h6: return 10'b0110001110;
      4'h7: return 10'b0100111100;
      4'h8: return 10'b1011001100;
      4'h9: return 10'b0100111001;
      4'hA: return 10'b0110011100;
      4'hB: return 10'b1011000110;
      4'hC: return 10'b1010001110;
      4'hD: return 10'b1001110001;
      4'hE: return 10'b0101100011;
      4'hF: return 10'b1011000011;
    endcase
  endfunction

  function automatic logic [9:0] ctl(input logic [1:0] d);
    unique case (d)
      2'b00: return 10'b1101010100;
      2'b01: return 10'b0010101011;
      2'b10: return 10'b0101010100;
      2'b11: return 10'b1010101011;
    endcase
  endfunction

  // Stage 1: transition-minimised word and its imbalance.
  logic [8:0]        qm, qm_c;
  logic signed [4:0] bal, bal_c;   // ones minus zeros in qm[7:0], -8..8
  logic [9:0]        fixed;
  logic              is_video;

  always_comb begin
    logic [3:0] n1d, n1q;
    logic       use_xnor;
    n1d      = 4'($countones(video));
    use_xnor = (n1d > 4) || (n1d == 4 && !video[0]);
    qm_c[0]  = video[0];
    for (int i = 1; i < 8; i++)
      qm_c[i] = use_xnor ? ~(qm_c[i-1] ^ video[i]) : (qm_c[i-1] ^ video[i]);
    qm_c[8]  = ~use_xnor;
    n1q      = 4'($countones(qm_c[7:0]));
    bal_c    = $signed({n1q, 1'b0}) - 5'sd8;
  end

  always_ff @(posedge clk) begin
    qm       <= qm_c;
    bal      <= bal_c;
    is_video <= (period == P_VIDEO);
    unique case (period)
      P_VGUARD: fixed <= VGUARD;
      P_TERC4:  fixed <= terc4(nibble);
      P_DGUARD: fixed <= (CHANNEL == 0) ? terc4(nibble) : 10'b0100110011;
      default:  fixed <= ctl(ctrl);
    endcase
  end

  // Stage 2: DC balance (Figure 5-7).
  logic signed [5:0] cnt;
  always_ff @(posedge clk) begin
    if (rst) begin
      tmds <= '0;
      cnt  <= '0;
    end else if (!is_video) begin
      tmds <= fixed;
      cnt  <= '0;
    end else if (cnt == 0 || bal == 0) begin
      tmds <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
      cnt  <= qm[8] ? cnt + bal : cnt - bal;
    end else if ((cnt > 0) == (bal > 0)) begin
      tmds <= {1'b1, qm[8], ~qm[7:0]};
      cnt  <= cnt - bal + (qm[8] ? 6'sd2 : 6'sd0);
    end else begin
      tmds <= {1'b0, qm[8], qm[7:0]};
      cnt  <= cnt + bal - (qm[8] ? 6'sd0 : 6'sd2);
    end
  end
endmodule
