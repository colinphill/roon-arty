// Generated from the HDMI 1.3a text (5.4.2, 5.4.3). Independent of the RTL tables.
package hdmi_codes_pkg;
  // A received packet: header bytes, body bytes, pixel clock count at arrival
  typedef struct {
    logic [7:0] hb [3];
    logic [7:0] pb [28];
    longint     t;
  } rx_pkt_t;

  // Returns {found, value}
  function automatic logic [4:0] terc4_dec(input logic [9:0] q);
    case (q)
      10'b1010011100: return {1'b1, 4'b0000};
      10'b1001100011: return {1'b1, 4'b0001};
      10'b1011100100: return {1'b1, 4'b0010};
      10'b1011100010: return {1'b1, 4'b0011};
      10'b0101110001: return {1'b1, 4'b0100};
      10'b0100011110: return {1'b1, 4'b0101};
      10'b0110001110: return {1'b1, 4'b0110};
      10'b0100111100: return {1'b1, 4'b0111};
      10'b1011001100: return {1'b1, 4'b1000};
      10'b0100111001: return {1'b1, 4'b1001};
      10'b0110011100: return {1'b1, 4'b1010};
      10'b1011000110: return {1'b1, 4'b1011};
      10'b1010001110: return {1'b1, 4'b1100};
      10'b1001110001: return {1'b1, 4'b1101};
      10'b0101100011: return {1'b1, 4'b1110};
      10'b1011000011: return {1'b1, 4'b1111};
      default: return '0;
    endcase
  endfunction
  // Returns {found, D1, D0}
  function automatic logic [2:0] ctl_dec(input logic [9:0] q);
    case (q)
      10'b1101010100: return 3'b100;
      10'b0010101011: return 3'b101;
      10'b0101010100: return 3'b110;
      10'b1010101011: return 3'b111;
      default: return '0;
    endcase
  endfunction
endpackage
