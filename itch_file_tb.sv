// Streams a length-prefixed ITCH capture through the framer and
// parser, printing one line per decoded message. The format
// matches tools/itch_ref.py so the two can be diffed.
//
//   ./sim_file +file=trade.itch > dut.txt

module itch_file_tb;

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

  itch_parser uut (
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

  always #5 clk = ~clk;

  int n_msg, n_err, n_mismatch;

  // outputs settle at the same edge msg_valid rises, so sampling
  // one cycle later reads the message that just completed
  always @(posedge clk) begin
    if (!rst && msg_valid) begin
      n_msg <= n_msg + 1;
      case (msg_type)
        "A":
        $display("A|%0d|%0d|%0d|%0d|%s|%0d|%s|%0d", stock_locate, tracking_number, timestamp,
                 order_ref, buy_sell, shares, stock_symbol, price);
        "F":
        $display("F|%0d|%0d|%0d|%0d|%s|%0d|%s|%0d|%s", stock_locate, tracking_number, timestamp,
                 order_ref, buy_sell, shares, stock_symbol, price, attribution);
        "E":
        $display("E|%0d|%0d|%0d|%0d|%0d|%0d", stock_locate, tracking_number, timestamp, order_ref,
                 shares, match_number);
        "C":
        $display("C|%0d|%0d|%0d|%0d|%0d|%0d|%s|%0d", stock_locate, tracking_number, timestamp,
                 order_ref, shares, match_number, printable, price);
        "X":
        $display("X|%0d|%0d|%0d|%0d|%0d", stock_locate, tracking_number, timestamp, order_ref,
                 shares);
        "D":
        $display("D|%0d|%0d|%0d|%0d", stock_locate, tracking_number, timestamp, order_ref);
        "U":
        $display("U|%0d|%0d|%0d|%0d|%0d|%0d|%0d", stock_locate, tracking_number, timestamp,
                 order_ref, new_order_ref, shares, price);
        "P":
        $display("P|%0d|%0d|%0d|%0d|%s|%0d|%s|%0d|%0d", stock_locate, tracking_number, timestamp,
                 order_ref, buy_sell, shares, stock_symbol, price, match_number);
        "Q":
        $display("Q|%0d|%0d|%0d|%0d|%s|%0d|%0d|%s", stock_locate, tracking_number, timestamp,
                 shares, stock_symbol, price, match_number, cross_type);
        default: ;
      endcase
    end
    if (!rst && frame_error) n_err <= n_err + 1;
    if (!rst && length_mismatch) n_mismatch <= n_mismatch + 1;
  end

  int    fd;
  int    c;
  string fname;

  initial begin
    n_msg      = 0;
    n_err      = 0;
    n_mismatch = 0;

    if (!$value$plusargs("file=%s", fname)) fname = "trade.itch";
    fd = $fopen(fname, "rb");
    if (fd == 0) begin
      $fdisplay(32'h8000_0002, "cannot open %s", fname);
      $finish(0);  // keep stdout to decoded messages only
    end

    drv_valid = 1'b0;
    // the synchronizer holds reset for two more edges, so wait for
    // the release rather than assuming a byte count
    #12 rst_in = 0;
    while (rst) @(posedge clk);

    // one byte per clock, byte_valid never drops
    forever begin
      c = $fgetc(fd);
      if (c < 0) break;
      @(negedge clk);
      drv_byte  = c[7:0];
      drv_valid = 1'b1;
    end

    @(negedge clk);
    drv_valid = 1'b0;
    repeat (8) @(posedge clk);

    $fdisplay(32'h8000_0002, "%s: %0d decoded, %0d frame_error, %0d length_mismatch", fname, n_msg,
              n_err, n_mismatch);
    $fclose(fd);
    $finish(0);  // keep stdout to decoded messages only
  end

endmodule
