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
  typedef enum logic [2:0] {
    IDLE,
    CAPTURE,
    SKIP,
    DECODE,
    ERROR
  } state_t;

  state_t state;

  //----------------------------------------------------------
  // Frame buffer — sized for the longest decoded message (Add
  // Order, 36). Longer types are skipped, never buffered.
  //----------------------------------------------------------
  localparam int FrameMaxLen = 36;

  logic [7:0] frame[FrameMaxLen];
  logic [5:0] byte_index;  // also the skip counter, so 0..49 ('I')
  logic [5:0] target_len;  // resolved once type byte seen

  //----------------------------------------------------------
  // Every ITCH 5.0 message length, including the type byte.
  // Types outside the decoded set still need a length so the
  // stream can be stepped over without losing alignment.
  //----------------------------------------------------------
  function automatic logic [5:0] len_for_type(input logic [7:0] t);
    case (t)
      "S": len_for_type = 6'd12;  // System Event
      "R": len_for_type = 6'd39;  // Stock Directory
      "H": len_for_type = 6'd25;  // Stock Trading Action
      "Y": len_for_type = 6'd20;  // Reg SHO Restriction
      "L": len_for_type = 6'd26;  // Market Participant Position
      "V": len_for_type = 6'd35;  // MWCB Decline Level
      "W": len_for_type = 6'd12;  // MWCB Status
      "K": len_for_type = 6'd28;  // IPO Quoting Period Update
      "J": len_for_type = 6'd35;  // LULD Auction Collar
      "h": len_for_type = 6'd21;  // Operational Halt
      "A": len_for_type = 6'd36;  // Add Order (No MPID)
      "F": len_for_type = 6'd40;  // Add Order with MPID
      "E": len_for_type = 6'd31;  // Order Executed
      "C": len_for_type = 6'd36;  // Order Executed With Price
      "X": len_for_type = 6'd23;  // Order Cancel
      "D": len_for_type = 6'd19;  // Order Delete
      "U": len_for_type = 6'd35;  // Order Replace
      "P": len_for_type = 6'd44;  // Trade (Non-Cross)
      "Q": len_for_type = 6'd40;  // Cross Trade
      "B": len_for_type = 6'd19;  // Broken Trade
      "I": len_for_type = 6'd50;  // NOII
      "N": len_for_type = 6'd20;  // RPII
      "O": len_for_type = 6'd48;  // Direct Listing Capital Raise
      default: len_for_type = 6'd0;  // not an ITCH message type
    endcase
  endfunction

  function automatic logic decodes(input logic [7:0] t);
    decodes = (t == "A") || (t == "E") || (t == "X");
  endfunction

  //----------------------------------------------------------
  // Length decides the route: decodable types are buffered,
  // other ITCH types are stepped over, and a length of zero
  // means the byte is not a message type at all.
  //----------------------------------------------------------
  function automatic state_t start_state(input logic [7:0] t);
    if (len_for_type(t) == 0) start_state = ERROR;
    else if (decodes(t)) start_state = CAPTURE;
    else start_state = SKIP;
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
            state      <= start_state(byte_in);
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
            state      <= start_state(byte_in);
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
