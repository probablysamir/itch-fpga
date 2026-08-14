// Drives itch_book directly rather than through the parser, so each
// test names the exact message it wants. Ladder is placed at $100.00
// with penny ticks, so bin N sits at 1000000 + 100*N.

module itch_book_tb;

  localparam int NL = 3;
  localparam logic [31:0] Base = 32'd1000000;
  localparam logic [31:0] Tick = 32'd100;

  logic clk = 0;
  logic rst_in = 1;
  logic rst;

  itch_reset_sync rsync (
      .clk(clk),
      .rst_in(rst_in),
      .rst_out(rst)
  );

  logic        msg_valid;
  logic [ 7:0] msg_type;
  logic [15:0] stock_locate;
  logic [63:0] order_ref;
  logic [63:0] new_order_ref;
  logic [ 7:0] buy_sell;
  logic [31:0] shares;
  logic [31:0] price;

  logic [31:0] bid_price [NL];
  logic [31:0] bid_shares[NL];
  logic [31:0] ask_price [NL];
  logic [31:0] ask_shares[NL];
  logic        book_valid;
  logic        overrun;
  logic        collision;
  logic        unknown_ref;
  logic        bad_price;

  itch_book #(
      .TargetLocate(16'd1),
      .OrderIdxBits(8),
      .LadderBits(8),
      .PriceBase(Base),
      .PriceTick(Tick),
      .NLevels(NL)
  ) uut (
      .clk(clk),
      .rst(rst),
      .msg_valid(msg_valid),
      .msg_type(msg_type),
      .stock_locate(stock_locate),
      .order_ref(order_ref),
      .new_order_ref(new_order_ref),
      .buy_sell(buy_sell),
      .shares(shares),
      .price(price),
      .bid_price(bid_price),
      .bid_shares(bid_shares),
      .ask_price(ask_price),
      .ask_shares(ask_shares),
      .book_valid(book_valid),
      .overrun(overrun),
      .collision(collision),
      .unknown_ref(unknown_ref),
      .bad_price(bad_price)
  );

  always #5 clk = ~clk;

  int  fails = 0;
  logic err_seen;

  // one message, then wait for the book to settle. Anything sent
  // before book_valid would be counted as an overrun, so every test
  // runs to completion before the next starts.
  task automatic send(input logic [7:0] t, input logic [63:0] r, input logic [63:0] nr,
                      input logic buy, input logic [31:0] sh, input logic [31:0] px);
    int guard;
    @(negedge clk);
    msg_type      = t;
    order_ref     = r;
    new_order_ref = nr;
    buy_sell      = buy ? "B" : "S";
    shares        = sh;
    price         = px;
    stock_locate  = 16'd1;
    msg_valid     = 1'b1;
    @(negedge clk);
    msg_valid = 1'b0;

    err_seen = 1'b0;
    guard    = 0;
    while (!book_valid && !err_seen && guard < 40) begin
      @(posedge clk);
      #1;
      if (collision || unknown_ref || bad_price) err_seen = 1'b1;
      guard++;
    end
    @(negedge clk);
  endtask

  task automatic expect_bid(input int lvl, input logic [31:0] px, input logic [31:0] sh,
                            input string what);
    if (bid_price[lvl] !== px || bid_shares[lvl] !== sh) begin
      $display("FAIL: %s, bid[%0d] = %0d/%0d, expected %0d/%0d", what, lvl, bid_price[lvl],
               bid_shares[lvl], px, sh);
      fails++;
    end
  endtask

  task automatic expect_ask(input int lvl, input logic [31:0] px, input logic [31:0] sh,
                            input string what);
    if (ask_price[lvl] !== px || ask_shares[lvl] !== sh) begin
      $display("FAIL: %s, ask[%0d] = %0d/%0d, expected %0d/%0d", what, lvl, ask_price[lvl],
               ask_shares[lvl], px, sh);
      fails++;
    end
  endtask

  initial begin
    msg_valid = 0;
    #12 rst_in = 0;
    while (rst) @(posedge clk);

    // two bids, the higher one has to come out on top regardless of
    // the order they arrived in
    send("A", 64'd1, 64'd0, 1'b1, 32'd100, Base + 5 * Tick);
    send("A", 64'd2, 64'd0, 1'b1, 32'd200, Base + 3 * Tick);
    expect_bid(0, Base + 5 * Tick, 32'd100, "two bids");
    expect_bid(1, Base + 3 * Tick, 32'd200, "two bids");
    if (fails == 0) $display("PASS: bids ranked high to low");

    send("A", 64'd3, 64'd0, 1'b0, 32'd150, Base + 8 * Tick);
    expect_ask(0, Base + 8 * Tick, 32'd150, "first ask");
    expect_bid(0, Base + 5 * Tick, 32'd100, "first ask");
    if (fails == 0) $display("PASS: ask side independent of bid side");

    // aggregation: a second order at a price already on the ladder
    send("A", 64'd4, 64'd0, 1'b1, 32'd50, Base + 5 * Tick);
    expect_bid(0, Base + 5 * Tick, 32'd150, "aggregate");
    if (fails == 0) $display("PASS: two orders at one price aggregate");

    // deleting one of them leaves the level standing
    send("D", 64'd4, 64'd0, 1'b0, 32'd0, 32'd0);
    expect_bid(0, Base + 5 * Tick, 32'd100, "partial level delete");
    send("D", 64'd1, 64'd0, 1'b0, 32'd0, 32'd0);
    expect_bid(0, Base + 3 * Tick, 32'd200, "level emptied");
    if (fails == 0) $display("PASS: delete empties a level and promotes the next");

    // cancel and execute both take shares off without a price
    send("X", 64'd2, 64'd0, 1'b0, 32'd50, 32'd0);
    expect_bid(0, Base + 3 * Tick, 32'd150, "cancel");
    send("E", 64'd3, 64'd0, 1'b0, 32'd50, 32'd0);
    expect_ask(0, Base + 8 * Tick, 32'd100, "execute");
    if (fails == 0) $display("PASS: cancel and execute reduce the resting order");

    // replace is a delete and an add, and it keeps the original side
    send("U", 64'd2, 64'd7, 1'b0, 32'd300, Base + 7 * Tick);
    expect_bid(0, Base + 7 * Tick, 32'd300, "replace");
    expect_bid(1, 32'd0, 32'd0, "replace clears old level");
    if (fails == 0) $display("PASS: replace moves the order and keeps its side");

    // a reference the book never saw, and one it has already removed
    send("D", 64'd999, 64'd0, 1'b0, 32'd0, 32'd0);
    if (!err_seen) begin
      $display("FAIL: unknown reference not flagged");
      fails++;
    end else $display("PASS: unknown reference flagged");

    // off the tick grid, which would otherwise share a bin with the
    // price below it
    send("A", 64'd20, 64'd0, 1'b1, 32'd10, Base + 5 * Tick + 32'd1);
    if (!err_seen) begin
      $display("FAIL: sub-tick price not flagged");
      fails++;
    end else $display("PASS: sub-tick price flagged");

    // low bits of the reference collide with order 7, which is live
    send("A", 64'd263, 64'd0, 1'b1, 32'd10, Base + 2 * Tick);
    if (!err_seen) begin
      $display("FAIL: order table collision not flagged");
      fails++;
    end else $display("PASS: order table collision flagged");

    if (fails == 0) $display("PASS: %0d checks, no failures", 9);
    else $display("FAIL: %0d checks failed", fails);
    $finish(0);
  end

endmodule
