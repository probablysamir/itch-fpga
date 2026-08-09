// Parses the NASDAQ TotalView-ITCH 5.0 messages an order book
// needs:
//   'A' - Add Order (No MPID Attribution)
//   'F' - Add Order with MPID Attribution
//   'E' - Order Executed
//   'C' - Order Executed With Price
//   'X' - Order Cancel
//   'D' - Order Delete
//   'U' - Order Replace
//   'P' - Trade (Non-Cross)
//   'Q' - Cross Trade
//
// Assumes byte-wide input, one byte per clock cycle, arriving
// in order (offset 0 first). All multi-byte integer fields in
// ITCH are big-endian.

module itch_parser
  import itch_pkg::*;
(
    input logic clk,
    input logic rst,

    input logic [7:0] byte_in,
    input logic       byte_valid, // pulses high when byte_in holds a new byte

    output logic        msg_valid,        // pulses high for one cycle when msg_out is ready
    output logic [ 7:0] msg_type,
    output logic [15:0] stock_locate,
    output logic [15:0] tracking_number,
    output logic [47:0] timestamp,
    output logic [63:0] order_ref,        // 'U' puts the original order here; none on 'Q'
    output logic [63:0] new_order_ref,    // 'U'
    output logic [ 7:0] buy_sell,         // 'A' 'F' 'P'
    output logic [63:0] shares,           // Shares / Executed / Cancelled, per type
    output logic [63:0] stock_symbol,     // 'A' 'F' 'P' 'Q'
    output logic [31:0] price,            // 'A' 'F' 'C' 'U' 'P' 'Q'
    output logic [63:0] match_number,     // 'E' 'C' 'P' 'Q'
    output logic [31:0] attribution,      // 'F', MPID
    output logic [ 7:0] printable,        // 'C'
    output logic [ 7:0] cross_type,       // 'Q'
    output logic        frame_error       // flags unrecognized message type
);

  typedef enum logic [2:0] {
    IDLE,
    CAPTURE,
    SKIP,
    DECODE,
    ERROR
  } state_t;

  state_t state;

  // Sized for the longest decoded message, Trade at 44. Longer
  // types are skipped, never buffered.
  localparam int FrameMaxLen = 44;

  logic [7:0] frame[FrameMaxLen];
  logic [5:0] byte_index;  // also the skip counter, so 0..49 ('I')
  logic [5:0] target_len;  // resolved once type byte seen

  // Big-endian reads at a byte offset into the frame buffer, so
  // the decode below can be checked against the spec's
  // offset/size table line by line.
  function automatic logic [15:0] be16(input int o);
    be16 = {frame[o], frame[o+1]};
  endfunction

  function automatic logic [31:0] be32(input int o);
    be32 = {frame[o], frame[o+1], frame[o+2], frame[o+3]};
  endfunction

  function automatic logic [47:0] be48(input int o);
    be48 = {frame[o], frame[o+1], frame[o+2], frame[o+3], frame[o+4], frame[o+5]};
  endfunction

  function automatic logic [63:0] be64(input int o);
    be64 = {
      frame[o],
      frame[o+1],
      frame[o+2],
      frame[o+3],
      frame[o+4],
      frame[o+5],
      frame[o+6],
      frame[o+7]
    };
  endfunction

  // Length decides the route: decodable types are buffered,
  // other ITCH types are stepped over, and a length of zero
  // means the byte is not a message type at all.
  function automatic state_t start_state(input logic [7:0] t);
    if (len_for_type(t) == 0) start_state = ERROR;
    else if (decodes(t)) start_state = CAPTURE;
    else start_state = SKIP;
  endfunction

  // Main FSM
  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      state       <= IDLE;
      byte_index  <= '0;
      target_len  <= '0;
      msg_valid   <= 1'b0;
      frame_error <= 1'b0;
    end else begin
      msg_valid <= 1'b0;  // default: pulse only in DECODE

      case (state)
        IDLE: begin
          frame_error <= 1'b0;
          if (byte_valid) begin
            frame[0]   <= byte_in;
            byte_index <= 6'd1;
            target_len <= len_for_type(byte_in);
            state      <= start_state(byte_in);
          end
        end

        CAPTURE: begin
          if (byte_valid) begin
            frame[byte_index] <= byte_in;
            if (byte_index == target_len - 1) state <= DECODE;
            else byte_index <= byte_index + 6'd1;
          end
        end

        // Known length, no decoder: step over it so the next
        // type byte still lands on a message boundary.
        SKIP: begin
          if (byte_valid) begin
            if (byte_index == target_len - 1) begin
              byte_index <= '0;
              state      <= IDLE;
            end else begin
              byte_index <= byte_index + 6'd1;
            end
          end
        end

        DECODE: begin
          // Common header. On 'U' the order reference is the original
          // order. 'Q' is the exception: a cross trade has no order
          // reference and puts its 8-byte share count at offset 11.
          msg_type        <= frame[0];
          stock_locate    <= be16(1);
          tracking_number <= be16(3);
          timestamp       <= be48(5);
          if (frame[0] != "Q") order_ref <= be64(11);

          // Grouped the way the spec relates the types: 'F' is 'A'
          // plus an MPID, 'P' is 'A' plus a match number, and 'C' is
          // 'E' plus a printable flag and an execution price.
          case (frame[0])
            "A", "F", "P": begin
              buy_sell     <= frame[19];
              shares       <= {32'd0, be32(20)};
              stock_symbol <= be64(24);
              price        <= be32(32);
              if (frame[0] == "F") attribution <= be32(36);
              if (frame[0] == "P") match_number <= be64(36);
            end
            "E", "C": begin
              shares       <= {32'd0, be32(19)};
              match_number <= be64(23);
              if (frame[0] == "C") begin
                printable <= frame[31];
                price     <= be32(32);
              end
            end
            "X": begin
              shares <= {32'd0, be32(19)};
            end
            "U": begin
              new_order_ref <= be64(19);
              shares        <= {32'd0, be32(27)};
              price         <= be32(31);
            end
            // The only decoded type without an order reference, and the
            // only one whose share count is 8 bytes rather than 4.
            "Q": begin
              shares       <= be64(11);
              stock_symbol <= be64(19);
              price        <= be32(27);
              match_number <= be64(31);
              cross_type   <= frame[39];
            end
            "D": ;  // header is the whole message
            default: frame_error <= 1'b1;
          endcase

          msg_valid <= 1'b1;

          // back-to-back messages leave no idle cycle, so this byte is
          // already the next type byte, so latch it the way IDLE does
          if (byte_valid) begin
            frame[0]   <= byte_in;
            byte_index <= 6'd1;
            target_len <= len_for_type(byte_in);
            state      <= start_state(byte_in);
          end else begin
            byte_index <= '0;
            state      <= IDLE;
          end
        end

        ERROR: begin
          frame_error <= 1'b1;
          byte_index  <= '0;
          if (byte_valid)  // drop this byte, next one gets retried as a type
            state <= IDLE;
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
