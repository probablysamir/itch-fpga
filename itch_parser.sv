//==============================================================
// itch_parser.sv
// Parses a subset of NASDAQ TotalView-ITCH 5.0 messages:
//   'A' - Add Order (No MPID Attribution)
//   'E' - Order Executed
//   'X' - Order Cancel
//
// Assumes byte-wide input, one byte per clock cycle, arriving
// in order (offset 0 first). All multi-byte integer fields in
// ITCH are big-endian.
//==============================================================

module itch_parser (
    input logic clk,
    input logic rst,

    input logic [7:0] byte_in,
    input logic       byte_valid, // pulses high when byte_in holds a new byte

    output logic        msg_valid,        // pulses high for one cycle when msg_out is ready
    output logic [ 7:0] msg_type,
    output logic [15:0] stock_locate,
    output logic [15:0] tracking_number,
    output logic [47:0] timestamp,
    output logic [63:0] order_ref,
    output logic [ 7:0] buy_sell,         // valid only for 'A'
    output logic [31:0] shares,           // Shares / Executed Shares / Cancelled Shares
    output logic [63:0] stock_symbol,     // valid only for 'A'
    output logic [31:0] price,            // valid only for 'A'
    output logic [63:0] match_number,     // valid only for 'E'
    output logic        frame_error       // flags unrecognized message type
);

  //----------------------------------------------------------
  // FSM states
  //----------------------------------------------------------
  typedef enum logic [1:0] {
    IDLE,
    CAPTURE,
    DECODE,
    ERROR
  } state_t;

  state_t state;

  //----------------------------------------------------------
  // Frame buffer — largest supported message is 36 bytes (Add Order)
  //----------------------------------------------------------
  localparam int FrameMaxLen = 36;

  logic [7:0] frame[FrameMaxLen];
  logic [5:0] byte_index;  // 0..35, covers MAX_LEN
  logic [5:0] target_len;  // resolved once type byte seen

  //----------------------------------------------------------
  // Resolve expected frame length from message type byte
  //----------------------------------------------------------
  function automatic logic [5:0] len_for_type(input logic [7:0] t);
    case (t)
      "A": len_for_type = 6'd36;
      "E": len_for_type = 6'd31;
      "X": len_for_type = 6'd23;
      default: len_for_type = 6'd0;  // unrecognized
    endcase
  endfunction

  //----------------------------------------------------------
  // Main FSM
  //----------------------------------------------------------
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
        //--------------------------------------------
        IDLE: begin
          frame_error <= 1'b0;
          if (byte_valid) begin
            frame[0]   <= byte_in;
            byte_index <= 6'd1;
            target_len <= len_for_type(byte_in);
            state      <= state_t'((len_for_type(byte_in) == 0) ? ERROR : CAPTURE);
          end
        end

        //--------------------------------------------
        CAPTURE: begin
          if (byte_valid) begin
            frame[byte_index] <= byte_in;
            if (byte_index == target_len - 1) state <= DECODE;
            else byte_index <= byte_index + 6'd1;
          end
        end

        //--------------------------------------------
        DECODE: begin
          // Common header — offsets identical across all 3 types
          msg_type <= frame[0];
          stock_locate <= {frame[1], frame[2]};
          tracking_number <= {frame[3], frame[4]};
          timestamp <= {frame[5], frame[6], frame[7], frame[8], frame[9], frame[10]};
          order_ref <= {
            frame[11], frame[12], frame[13], frame[14], frame[15], frame[16], frame[17], frame[18]
          };

          case (frame[0])
            "A": begin
              buy_sell <= frame[19];
              shares <= {frame[20], frame[21], frame[22], frame[23]};
              stock_symbol <= {
                frame[24],
                frame[25],
                frame[26],
                frame[27],
                frame[28],
                frame[29],
                frame[30],
                frame[31]
              };
              price <= {frame[32], frame[33], frame[34], frame[35]};
            end
            "E": begin
              shares <= {frame[19], frame[20], frame[21], frame[22]};
              match_number <= {
                frame[23],
                frame[24],
                frame[25],
                frame[26],
                frame[27],
                frame[28],
                frame[29],
                frame[30]
              };
            end
            "X": begin
              shares <= {frame[19], frame[20], frame[21], frame[22]};
            end
            default: frame_error <= 1'b1;
          endcase

          msg_valid <= 1'b1;

          // back-to-back messages leave no idle cycle, so this byte is
          // already the next type byte — same latch IDLE does
          if (byte_valid) begin
            frame[0]   <= byte_in;
            byte_index <= 6'd1;
            target_len <= len_for_type(byte_in);
            state      <= state_t'((len_for_type(byte_in) == 0) ? ERROR : CAPTURE);
          end else begin
            byte_index <= '0;
            state      <= IDLE;
          end
        end

        //--------------------------------------------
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
