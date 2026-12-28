// Built-in test source. Produces the same interleaved 32-bit words the DMA
// path would, with a different tone on every channel: S32_LE PCM, or
// DSD_U32_BE from a second-order delta-sigma modulator.
module tone_gen (
  input  logic        clk,
  input  logic        en,
  input  logic        dsd,
  input  logic [3:0]  nch,
  input  logic [7:0]  ch_on,        // channels that sound; the rest are silent
  input  logic [1:0]  rate_shift,   // frame rate: 0 = 44.1/48k, 1 = x2, 2 = x4
  output logic        m_valid,
  output logic [31:0] m_data,
  input  logic        m_ready
);
  // Phase steps for a 48 kHz frame rate: 300, 400, 500, 600, 750, 900, 1100, 1300 Hz
  function automatic logic [23:0] step(input logic [2:0] ch);
    unique case (ch)
      3'd0: return 24'd104858;
      3'd1: return 24'd139810;
      3'd2: return 24'd174763;
      3'd3: return 24'd209715;
      3'd4: return 24'd262144;
      3'd5: return 24'd314573;
      3'd6: return 24'd384478;
      3'd7: return 24'd454383;
    endcase
  endfunction

  typedef enum logic [2:0] {T_PHASE, T_SQUARE, T_SCALE, T_MOD, T_OUT} state_e;
  state_e             state;
  logic [2:0]         ch;
  logic [4:0]         bitn;
  logic [23:0]        phase [8];
  logic signed [19:0] e1 [8], e2 [8];
  logic [31:0]        bits;

  // Parabolic sine: 4*u*(1-u) over each half cycle, scaled to about -18 dBFS.
  logic [23:0]        ph;
  logic [15:0]        u;
  logic [31:0]        prod;
  logic signed [15:0] sine;
  always_comb ph = phase[ch];

  // Error-feedback modulator, full scale = +/-32768
  logic signed [19:0] w, err;
  always_comb begin
    w   = 20'(sine) + (e1[ch] <<< 1) - e2[ch];
    err = w[19] ? w + 20'sd32768 : w - 20'sd32768;
  end

  always_ff @(posedge clk) begin
    if (!en) begin
      state   <= T_PHASE;
      ch      <= '0;
      m_valid <= 1'b0;
      for (int i = 0; i < 8; i++) begin
        phase[i] <= '0;
        e1[i]    <= '0;
        e2[i]    <= '0;
      end
    end else begin
      unique case (state)
        T_PHASE: begin
          phase[ch] <= phase[ch] + (step(ch) >> rate_shift);
          u         <= ph[22:7];
          state     <= T_SQUARE;
        end
        T_SQUARE: begin
          prod  <= u * 16'(16'd0 - u);       // peak 2^30 at u = 0.5
          state <= T_SCALE;
        end
        T_SCALE: begin
          sine  <= !ch_on[ch] ? '0 : ph[23] ? -$signed({3'b0, prod[30:18]}) : $signed({3'b0, prod[30:18]});
          bitn  <= '0;
          state <= dsd ? T_MOD : T_OUT;
        end
        T_MOD: begin
          bits   <= {bits[30:0], ~w[19]};
          e1[ch] <= err;
          e2[ch] <= e1[ch];
          bitn   <= bitn + 1'b1;
          if (bitn == 31) state <= T_OUT;
        end
        T_OUT:
          if (!m_valid) begin
            m_valid <= 1'b1;
            m_data  <= dsd ? {bits[7:0], bits[15:8], bits[23:16], bits[31:24]} : {sine, 16'd0};
          end else if (m_ready) begin
            m_valid <= 1'b0;
            ch      <= (4'(ch) + 1'b1 == nch) ? '0 : ch + 1'b1;
            state   <= T_PHASE;
          end
        default: state <= T_PHASE;
      endcase
    end
  end
endmodule
