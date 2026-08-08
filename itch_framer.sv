//==============================================================
// itch_framer.sv
// Strips the 2-byte big-endian length prefix that precedes every
// message in a NASDAQ ITCH daily file (and in a MoldUDP64 block),
// passing only message bytes downstream.
//
// The prefix also gives a second opinion on message length. When
// it disagrees with the type byte, the stream is not where the
// transport thinks it is — the one place a byte-serial parser can
// detect loss of sync without sequence numbers.
//==============================================================

module itch_framer
  import itch_pkg::*;
(
    input logic clk,
    input logic rst,

    input logic [7:0] byte_in,
    input logic       byte_valid,

    output logic [7:0] byte_out,
    output logic       byte_out_valid,
    output logic       length_mismatch  // pulses on the offending type byte
);

  typedef enum logic [1:0] {
    LEN_HI,
    LEN_LO,
    PAYLOAD
  } fstate_t;

  fstate_t     fstate;
  logic [15:0] frame_len;
  logic [15:0] bytes_left;

  // Payload is wired straight through; only the prefix is consumed,
  // so the parser sees no added latency.
  assign byte_out       = byte_in;
  assign byte_out_valid = byte_valid && (fstate == PAYLOAD);

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      fstate          <= LEN_HI;
      frame_len       <= '0;
      bytes_left      <= '0;
      length_mismatch <= 1'b0;
    end else begin
      length_mismatch <= 1'b0;

      if (byte_valid) begin
        case (fstate)
          LEN_HI: begin
            frame_len[15:8] <= byte_in;
            fstate          <= LEN_LO;
          end

          LEN_LO: begin
            frame_len[7:0] <= byte_in;
            bytes_left     <= {frame_len[15:8], byte_in};
            // a zero-length frame would underflow the counter
            if ({frame_len[15:8], byte_in} == 16'd0) fstate <= LEN_HI;
            else fstate <= PAYLOAD;
          end

          PAYLOAD: begin
            if (bytes_left == frame_len && len_for_type(byte_in) != 6'd0 &&
                {10'd0, len_for_type(byte_in)} != frame_len)
              length_mismatch <= 1'b1;

            bytes_left <= bytes_left - 16'd1;
            if (bytes_left == 16'd1) fstate <= LEN_HI;
          end

          default: fstate <= LEN_HI;
        endcase
      end
    end
  end

endmodule
