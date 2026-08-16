// Streams a capture through framer, parser and book, printing the
// top of book after every update. Format matches
// tools/itch_book_ref.py, and the parameters below have to match the
// constants at the top of that script or the two model different books
// and the diff is meaningless.

module itch_book_file_tb;

  localparam int NL = 5;
  localparam logic [15:0] Target = 16'd8162;  // UN
  localparam logic [31:0] Base = 32'd500000;
  localparam logic [31:0] Tick = 32'd100;

  logic clk = 0;
  logic rst_in = 1;
  logic rst;

  itch_reset_sync rsync (
      .clk(clk),
      .rst_in(rst_in),
      .rst_out(rst)
  );

  logic [7:0] drv_byte;
  logic       drv_valid;

  logic [7:0] fr_byte;
  logic       fr_valid;
  logic       length_mismatch;

  itch_framer framer (
      .clk(clk),
      .rst(rst),
      .byte_in(drv_byte),
      .byte_valid(drv_valid),
      .byte_out(fr_byte),
      .byte_out_valid(fr_valid),
      .length_mismatch(length_mismatch)
  );

  logic        msg_valid;
  logic [ 7:0] msg_type;
  logic [15:0] stock_locate;
  logic [15:0] tracking_number;
  logic [47:0] timestamp;
  logic [63:0] order_ref;
  logic [63:0] new_order_ref;
  logic [ 7:0] buy_sell;
  logic [63:0] shares;
  logic [63:0] stock_symbol;
  logic [31:0] price;
  logic [63:0] match_number;
  logic [31:0] attribution;
  logic [ 7:0] printable;
  logic [ 7:0] cross_type;
  logic        frame_error;

  itch_parser parser (
      .clk(clk),
      .rst(rst),
      .byte_in(fr_byte),
      .byte_valid(fr_valid),
      .msg_valid(msg_valid),
      .msg_type(msg_type),
      .stock_locate(stock_locate),
      .tracking_number(tracking_number),
      .timestamp(timestamp),
      .order_ref(order_ref),
      .new_order_ref(new_order_ref),
      .buy_sell(buy_sell),
      .shares(shares),
      .stock_symbol(stock_symbol),
      .price(price),
      .match_number(match_number),
      .attribution(attribution),
      .printable(printable),
      .cross_type(cross_type),
      .frame_error(frame_error)
  );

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
      .TargetLocate(Target),
      .OrderIdxBits(13),
      .LadderBits(12),
      .PriceBase(Base),
      .PriceTick(Tick),
      .NLevels(NL)
  ) book (
      .clk(clk),
      .rst(rst),
      .msg_valid(msg_valid),
      .msg_type(msg_type),
      .stock_locate(stock_locate),
      .order_ref(order_ref),
      .new_order_ref(new_order_ref),
      .buy_sell(buy_sell),
      .shares(shares[31:0]),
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

  int n_upd, n_ovr, n_col, n_unk, n_bad;

  always @(posedge clk) begin
    if (!rst) begin
      if (overrun) n_ovr <= n_ovr + 1;
      if (collision) n_col <= n_col + 1;
      if (unknown_ref) n_unk <= n_unk + 1;
      if (bad_price) n_bad <= n_bad + 1;
      if (book_valid) begin
        string s;
        n_upd <= n_upd + 1;
        s = "";
        for (int i = 0; i < NL; i++) s = {s, $sformatf("%0d,%0d|", bid_price[i], bid_shares[i])};
        for (int i = 0; i < NL; i++)
          s = {s, $sformatf("%0d,%0d", ask_price[i], ask_shares[i]), (i == NL - 1) ? "" : "|"};
        $display("%s", s);
      end
    end
  end

  int    fd;
  int    c;
  string fname;

  initial begin
    n_upd = 0;
    n_ovr = 0;
    n_col = 0;
    n_unk = 0;
    n_bad = 0;

    if (!$value$plusargs("file=%s", fname)) fname = "trade.itch";
    fd = $fopen(fname, "rb");
    if (fd == 0) begin
      $fdisplay(32'h8000_0002, "cannot open %s", fname);
      $finish(0);
    end

    drv_valid = 1'b0;
    #12 rst_in = 0;
    while (rst) @(posedge clk);

    forever begin
      c = $fgetc(fd);
      if (c < 0) break;
      @(negedge clk);
      drv_byte  = c[7:0];
      drv_valid = 1'b1;
    end

    @(negedge clk);
    drv_valid = 1'b0;
    repeat (32) @(posedge clk);

    $fdisplay(32'h8000_0002,
              "locate %0d: %0d updates, %0d collision, %0d unknown_ref, %0d bad_price, %0d overrun",
              Target, n_upd, n_col, n_unk, n_bad, n_ovr);
    $fclose(fd);
    $finish(0);
  end

endmodule
