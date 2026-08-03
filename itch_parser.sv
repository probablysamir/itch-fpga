//==============================================================
// itch_parser.sv
// Parses NASDAQ TotalView-ITCH 5.0 'A' (Add Order, No MPID
// Attribution) messages.
//
// Assumes byte-wide input, one byte per clock cycle, arriving
// in order (offset 0 first). All multi-byte integer fields in
// ITCH are big-endian.
//==============================================================

module itch_parser (
    input logic clk,
    input logic rst,

    input logic [7:0] byte_in,
    input logic       byte_valid,  // pulses high when byte_in holds a new byte

    output logic        msg_valid,        // pulses high for one cycle when msg_out is ready
    output logic [ 7:0] msg_type,
    output logic [15:0] stock_locate,
    output logic [15:0] tracking_number,
    output logic [47:0] timestamp,
    output logic [63:0] order_ref,
    output logic [ 7:0] buy_sell,
    output logic [31:0] shares,
    output logic [63:0] stock_symbol,
    output logic [31:0] price
);

  //----------------------------------------------------------
  // FSM states
  //----------------------------------------------------------
  typedef enum logic [1:0] {
    IDLE,
    CAPTURE,
    DECODE
  } state_t;

  state_t state;

  //----------------------------------------------------------
  // Frame buffer — Add Order is 36 bytes
  //----------------------------------------------------------
  localparam logic [5:0] FrameMaxLen = 6'd36;

  logic [7:0] frame[FrameMaxLen];
  logic [5:0] byte_index;  // 0..35, covers MAX_LEN

  //----------------------------------------------------------
  // Main FSM
  //----------------------------------------------------------
  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      state      <= IDLE;
      byte_index <= '0;
      msg_valid  <= 1'b0;
    end else begin
      msg_valid <= 1'b0;  // default: pulse only in DECODE

      case (state)
        //--------------------------------------------
        IDLE: begin
          if (byte_valid) begin
            frame[0]   <= byte_in;
            byte_index <= 6'd1;
            state      <= CAPTURE;
          end
        end

        //--------------------------------------------
        CAPTURE: begin
          if (byte_valid) begin
            frame[byte_index] <= byte_in;
            if (byte_index == FrameMaxLen - 1) state <= DECODE;
            else byte_index <= byte_index + 6'd1;
          end
        end

        //--------------------------------------------
        DECODE: begin
          msg_type <= frame[0];
          stock_locate <= {frame[1], frame[2]};
          tracking_number <= {frame[3], frame[4]};
          timestamp <= {frame[5], frame[6], frame[7], frame[8], frame[9], frame[10]};
          order_ref <= {
            frame[11], frame[12], frame[13], frame[14], frame[15], frame[16], frame[17], frame[18]
          };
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

          msg_valid  <= 1'b1;
          byte_index <= '0;
          state      <= IDLE;
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
