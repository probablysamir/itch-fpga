// Order book for one symbol, fed straight from itch_parser.
//
// Only 'A' and 'F' carry a price and a side. Everything after names an
// order by its 8-byte reference alone, so the book has to remember what
// each resting order was before it can remove anything. That table is
// most of the memory cost.
//
// The ladder is indexed by price, one bin per tick, so best bid is the
// highest occupied bin and best ask the lowest. Hashing would pack the
// bins tighter and be useless: the encoder needs price order.

module itch_book #(
    parameter logic [15:0] TargetLocate = 16'd0,
    parameter int OrderIdxBits = 13,
    parameter int LadderBits = 10,
    parameter logic [31:0] PriceBase = 32'd0,
    parameter logic [31:0] PriceTick = 32'd100,
    parameter int NLevels = 5
) (
    input logic clk,
    input logic rst,

    input logic        msg_valid,
    input logic [ 7:0] msg_type,
    input logic [15:0] stock_locate,
    input logic [63:0] order_ref,
    input logic [63:0] new_order_ref,
    input logic [ 7:0] buy_sell,
    input logic [31:0] shares,  // 'Q' is the only 8-byte count and it never reaches here
    input logic [31:0] price,

    output logic [31:0] bid_price [NLevels],
    output logic [31:0] bid_shares[NLevels],
    output logic [31:0] ask_price [NLevels],
    output logic [31:0] ask_shares[NLevels],
    output logic        book_valid,

    output logic overrun,      // message arrived while still working
    output logic collision,    // table slot held by a different order
    output logic unknown_ref,  // reference never added, or evicted
    output logic bad_price     // outside the ladder, or not on a tick
);

  localparam int OrderDepth = 1 << OrderIdxBits;
  localparam int LadderDepth = 1 << LadderBits;

  typedef struct packed {
    logic                  valid;
    logic [          63:0] ref_key;
    logic                  is_buy;
    logic [LadderBits-1:0] bin;
    logic [          31:0] shares;
  } order_t;

  order_t otab[OrderDepth];

  // A reference the book never saw has to read back invalid. FPGA
  // bitstreams clear block RAM at configuration; simulation would start
  // at X, where the valid check silently falls through.
  initial begin
    for (int i = 0; i < OrderDepth; i++) otab[i] = '0;
  end

  // Icarus will not field-select into an element of an unpacked
  // array of structs, so entries are always written whole.
  function automatic order_t mk_order(input logic v, input logic [63:0] k, input logic b,
                                      input logic [LadderBits-1:0] bn, input logic [31:0] sh);
    mk_order = order_t'({v, k, b, bn, sh});
  endfunction

  logic [31:0] bid_qty[LadderDepth];
  logic [31:0] ask_qty[LadderDepth];
  logic [LadderDepth-1:0] bid_occ, ask_occ;

  typedef enum logic [3:0] {
    IDLE,
    ADD_RD,
    ADD_WR,
    DEL_RD,
    DEL_CHK,
    DEL_WR,
    SCAN,
    SCAN_LAST
  } state_t;

  state_t state;

  // latched message, since the parser holds its outputs only until
  // the next msg_valid and the book takes several cycles
  logic [ 7:0] m_type;
  logic [63:0] m_ref;
  logic [63:0] m_newref;
  logic        m_buy;
  logic [31:0] m_shares;
  logic [31:0] m_price;

  logic [LadderBits-1:0] cur_bin;
  logic                  cur_buy;
  logic [          31:0] cur_delta;
  logic                  cur_add;
  logic                  pending_add;  // 'U' finishes as an add

  order_t ot_rd;
  logic [31:0] lad_rd;

  logic [OrderIdxBits-1:0] ot_addr;

  // price to bin, with the tick check. A price off the tick grid would
  // silently share a bin with its neighbour. PriceTick stays constant,
  // so synthesis gets a reciprocal multiply and not a divider.
  logic [31:0] bin_num;
  logic        bin_ok;

  // a price below PriceBase wraps the subtraction to near 2**32, so
  // the range check catches it without a separate underflow test
  always_comb begin
    bin_num = (m_price - PriceBase) / PriceTick;
    bin_ok  = (bin_num < LadderDepth) && (((m_price - PriceBase) % PriceTick) == 32'd0);
  end

  function automatic logic signed [31:0] highest_set(input logic [LadderDepth-1:0] v);
    highest_set = -1;
    for (int i = 0; i < LadderDepth; i++) if (v[i]) highest_set = i;
  endfunction

  function automatic logic signed [31:0] lowest_set(input logic [LadderDepth-1:0] v);
    lowest_set = -1;
    for (int i = LadderDepth - 1; i >= 0; i--) if (v[i]) lowest_set = i;
  endfunction

  logic [LadderDepth-1:0] bid_mask, ask_mask;
  int scan_i;

  wire is_del = (m_type == "D");
  wire is_rep = (m_type == "U");

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      state       <= IDLE;
      book_valid  <= 1'b0;
      overrun     <= 1'b0;
      collision   <= 1'b0;
      unknown_ref <= 1'b0;
      bad_price   <= 1'b0;
      bid_occ     <= '0;
      ask_occ     <= '0;
      pending_add <= 1'b0;
    end else begin
      book_valid  <= 1'b0;
      overrun     <= 1'b0;
      collision   <= 1'b0;
      unknown_ref <= 1'b0;
      bad_price   <= 1'b0;

      // a message landing outside IDLE is lost, so count it rather
      // than pretend the book still matches the feed
      if (msg_valid && state != IDLE && stock_locate == TargetLocate) overrun <= 1'b1;

      case (state)
        IDLE: begin
          if (msg_valid && stock_locate == TargetLocate) begin
            m_type   <= msg_type;
            m_ref    <= order_ref;
            m_newref <= new_order_ref;
            m_buy    <= (buy_sell == "B");
            m_shares <= shares[31:0];
            m_price  <= price;

            if ((msg_type == "A") || (msg_type == "F")) begin
              ot_addr <= order_ref[OrderIdxBits-1:0];
              state   <= ADD_RD;
            end else if ((msg_type == "D") || (msg_type == "E") || (msg_type == "C") ||
                         (msg_type == "X") || (msg_type == "U")) begin
              ot_addr <= order_ref[OrderIdxBits-1:0];
              state   <= DEL_RD;
            end
          end
        end

        // read first: an add onto an occupied slot is a collision,
        // and overwriting it would strand shares on the ladder
        ADD_RD: begin
          ot_rd <= otab[ot_addr];
          state <= ADD_WR;
        end

        ADD_WR: begin
          if (!bin_ok) begin
            bad_price <= 1'b1;
            state     <= IDLE;
          end else if (ot_rd.valid && ot_rd.ref_key != m_ref) begin
            collision <= 1'b1;
            state     <= IDLE;
          end else begin
            otab[ot_addr] <= mk_order(1'b1, m_ref, m_buy, bin_num[LadderBits-1:0], m_shares);
            cur_bin   <= bin_num[LadderBits-1:0];
            cur_buy   <= m_buy;
            cur_delta <= m_shares;
            cur_add   <= 1'b1;
            // the occupancy bit doubles as the ladder's valid bit, so
            // an untouched bin reads zero instead of whatever the RAM
            // powers up holding
            lad_rd    <= m_buy ? (bid_occ[bin_num[LadderBits-1:0]] ?
                                  bid_qty[bin_num[LadderBits-1:0]] : 32'd0)
                               : (ask_occ[bin_num[LadderBits-1:0]] ?
                                  ask_qty[bin_num[LadderBits-1:0]] : 32'd0);
            state     <= DEL_WR;
          end
        end

        DEL_RD: begin
          ot_rd <= otab[ot_addr];
          state <= DEL_CHK;
        end

        DEL_CHK: begin
          if (!ot_rd.valid || ot_rd.ref_key != m_ref) begin
            unknown_ref <= 1'b1;
            state       <= IDLE;
          end else begin
            // 'D' and 'U' take the whole order off the ladder, the
            // execute and cancel messages only take what they name
            cur_bin   <= ot_rd.bin;
            cur_buy   <= ot_rd.is_buy;
            cur_delta <= (is_del || is_rep) ? ot_rd.shares : m_shares;
            cur_add   <= 1'b0;
            lad_rd    <= ot_rd.is_buy ? (bid_occ[ot_rd.bin] ? bid_qty[ot_rd.bin] : 32'd0)
                                      : (ask_occ[ot_rd.bin] ? ask_qty[ot_rd.bin] : 32'd0);

            if (is_del || is_rep || ot_rd.shares <= m_shares)
              otab[ot_addr] <= mk_order(1'b0, ot_rd.ref_key, ot_rd.is_buy, ot_rd.bin, 32'd0);
            else
              otab[ot_addr] <= mk_order(1'b1, ot_rd.ref_key, ot_rd.is_buy, ot_rd.bin,
                                        ot_rd.shares - m_shares);

            pending_add <= is_rep;
            state       <= DEL_WR;
          end
        end

        // one write path for both directions, since the only
        // difference is the sign of the change
        DEL_WR: begin
          logic [31:0] nq;
          nq = cur_add ? (lad_rd + cur_delta) :
                         ((lad_rd > cur_delta) ? (lad_rd - cur_delta) : 32'd0);

          if (cur_buy) begin
            bid_qty[cur_bin] <= nq;
            bid_occ[cur_bin] <= (nq != 32'd0);
          end else begin
            ask_qty[cur_bin] <= nq;
            ask_occ[cur_bin] <= (nq != 32'd0);
          end

          if (pending_add) begin
            // the replace half of 'U': same slot rules as a fresh add
            pending_add <= 1'b0;
            m_ref       <= m_newref;
            m_buy       <= cur_buy;
            ot_addr     <= m_newref[OrderIdxBits-1:0];
            state       <= ADD_RD;
          end else begin
            bid_mask <= '1;
            ask_mask <= '1;
            scan_i   <= 0;
            state    <= SCAN;
          end
        end

        // the encoders live here rather than in a continuous
        // assignment so they run once per scan step instead of on
        // every event on a bitmap thousands of bits wide. Each pass
        // masks off what it took, so the next returns the level below
        SCAN: begin
          logic signed [31:0] bid_pick, ask_pick;
          logic bid_hit, ask_hit;

          bid_pick = highest_set(bid_occ & bid_mask);
          ask_pick = lowest_set(ask_occ & ask_mask);
          bid_hit  = (bid_pick >= 0);
          ask_hit  = (ask_pick >= 0);

          bid_price[scan_i]  <= bid_hit ? (PriceBase + bid_pick[31:0] * PriceTick) : 32'd0;
          bid_shares[scan_i] <= bid_hit ? bid_qty[bid_pick] : 32'd0;
          ask_price[scan_i]  <= ask_hit ? (PriceBase + ask_pick[31:0] * PriceTick) : 32'd0;
          ask_shares[scan_i] <= ask_hit ? ask_qty[ask_pick] : 32'd0;

          if (bid_hit) bid_mask[bid_pick] <= 1'b0;
          if (ask_hit) ask_mask[ask_pick] <= 1'b0;

          if (scan_i == NLevels - 1) state <= SCAN_LAST;
          else scan_i <= scan_i + 1;
        end

        SCAN_LAST: begin
          book_valid <= 1'b1;
          state      <= IDLE;
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
