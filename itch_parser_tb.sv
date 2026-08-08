//==============================================================
// itch_parser_tb.sv
// Feeds one Add Order ('A') message into itch_parser, byte by
// byte, and checks every decoded field against expected values.
//==============================================================

module itch_parser_tb;

  logic        clk = 0;
  logic        rst = 1;

  // stimulus, then a mux so the same tasks can drive the parser
  // directly or go through the framer with length prefixes
  logic [ 7:0] drv_byte;
  logic        drv_valid;
  logic        use_framer = 1'b0;

  logic [ 7:0] fr_byte;
  logic        fr_valid;
  logic        length_mismatch;

  wire  [ 7:0] byte_in = use_framer ? fr_byte : drv_byte;
  wire         byte_valid = use_framer ? fr_valid : drv_valid;

  itch_framer framer (
      .clk(clk),
      .rst(rst),
      .byte_in(drv_byte),
      .byte_valid(drv_valid && use_framer),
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
  logic [ 7:0] buy_sell;
  logic [31:0] shares;
  logic [63:0] stock_symbol;
  logic [31:0] price;
  logic [63:0] match_number;
  logic        frame_error;

  itch_parser uut (
      .clk(clk),
      .rst(rst),
      .byte_in(byte_in),
      .byte_valid(byte_valid),
      .msg_valid(msg_valid),
      .msg_type(msg_type),
      .stock_locate(stock_locate),
      .tracking_number(tracking_number),
      .timestamp(timestamp),
      .order_ref(order_ref),
      .buy_sell(buy_sell),
      .shares(shares),
      .stock_symbol(stock_symbol),
      .price(price),
      .match_number(match_number),
      .frame_error(frame_error)
  );

  always #5 clk = ~clk;

  // 36-byte Add Order frame, built to match spec offsets exactly.
  // Values chosen to be easy to verify by eye.
  logic [7:0] test_frame[36];

  task automatic send_byte(input logic [7:0] b);
    @(negedge clk);
    drv_byte   = b;
    drv_valid  = 1'b1;
    @(negedge clk);
    drv_valid  = 1'b0;
  endtask

  // byte_valid never drops: what a real feed looks like
  task automatic send_back_to_back(input int copies);
    for (int c = 0; c < copies; c++)
      for (int i = 0; i < 36; i++) begin
        @(negedge clk);
        drv_byte   = test_frame[i];
        drv_valid  = 1'b1;
      end
    @(negedge clk);
    drv_valid  = 1'b0;
  endtask

  // payload is deliberately full of A/E/X bytes — those must not
  // be mistaken for type bytes while the message is being skipped
  task automatic send_skippable(input logic [7:0] t, input int n);
    @(negedge clk);
    drv_byte   = t;
    drv_valid  = 1'b1;
    for (int i = 1; i < n; i++) begin
      @(negedge clk);
      case (i % 4)
        0: drv_byte = "A";
        1: drv_byte = "E";
        2: drv_byte = "X";
        default: drv_byte = 8'h00;
      endcase
    end
  endtask

  // one message in file format: 2-byte big-endian length, then body
  task automatic send_framed(input logic [7:0] t, input int n, input int claim);
    @(negedge clk);
    drv_byte   = claim[15:8];
    drv_valid  = 1'b1;
    @(negedge clk);
    drv_byte = claim[7:0];
    @(negedge clk);
    drv_byte = t;
    for (int i = 1; i < n; i++) begin
      @(negedge clk);
      drv_byte = (t == "A") ? test_frame[i] : 8'h00;
    end
  endtask

  int   msg_count;
  logic error_seen;
  logic mismatch_seen;

  always @(posedge clk) begin
    if (rst) begin
      msg_count     <= 0;
      error_seen    <= 1'b0;
      mismatch_seen <= 1'b0;
    end else begin
      if (msg_valid) msg_count <= msg_count + 1;
      if (frame_error) error_seen <= 1'b1;
      if (length_mismatch) mismatch_seen <= 1'b1;
    end
  end

  initial begin
    $dumpfile("itch_parser.vcd");
    $dumpvars(0, itch_parser_tb);
    // $dumpvars skips arrays; each word needs naming
    for (int i = 0; i < 36; i++) $dumpvars(0, uut.frame[i]);

    // ---- build test frame ----
    test_frame[0]  = "A";  // Message Type
    test_frame[1]  = 8'h00;
    test_frame[2]  = 8'h05;  // Stock Locate = 5
    test_frame[3]  = 8'h00;
    test_frame[4]  = 8'h2A;  // Tracking Number = 42
    // Timestamp (6 bytes) = 0x0000_0000_1234
    test_frame[5]  = 8'h00;
    test_frame[6]  = 8'h00;
    test_frame[7]  = 8'h00;
    test_frame[8]  = 8'h00;
    test_frame[9]  = 8'h12;
    test_frame[10] = 8'h34;
    // Order Reference Number (8 bytes) = 0x00000000000003E7 (999)
    test_frame[11] = 8'h00;
    test_frame[12] = 8'h00;
    test_frame[13] = 8'h00;
    test_frame[14] = 8'h00;
    test_frame[15] = 8'h00;
    test_frame[16] = 8'h00;
    test_frame[17] = 8'h03;
    test_frame[18] = 8'hE7;
    test_frame[19] = "B";  // Buy/Sell Indicator
    // Shares (4 bytes) = 100
    test_frame[20] = 8'h00;
    test_frame[21] = 8'h00;
    test_frame[22] = 8'h00;
    test_frame[23] = 8'h64;
    // Stock symbol = "AAPL    " (8 bytes, right-padded with spaces)
    test_frame[24] = "A";
    test_frame[25] = "A";
    test_frame[26] = "P";
    test_frame[27] = "L";
    test_frame[28] = " ";
    test_frame[29] = " ";
    test_frame[30] = " ";
    test_frame[31] = " ";
    // Price (4 bytes) = 0x000186A0 = 100000 ($10.0000, 4 implied decimals)
    test_frame[32] = 8'h00;
    test_frame[33] = 8'h01;
    test_frame[34] = 8'h86;
    test_frame[35] = 8'hA0;

    // ---- reset ----
    drv_valid      = 1'b0;
    #12 rst = 0;

    // ---- send frame ----
    for (int i = 0; i < 36; i++) send_byte(test_frame[i]);

    // wait for DECODE state to settle
    @(posedge clk);
    @(posedge clk);

    // ---- check ----
    if (msg_valid !== 1'b1) $display("FAIL: msg_valid not asserted");
    if (msg_type !== "A") $display("FAIL: msg_type = %s", msg_type);
    if (stock_locate !== 16'd5) $display("FAIL: stock_locate = %0d", stock_locate);
    if (tracking_number !== 16'd42) $display("FAIL: tracking_number = %0d", tracking_number);
    if (timestamp !== 48'h0000_0000_1234) $display("FAIL: timestamp = %0h", timestamp);
    if (order_ref !== 64'd999) $display("FAIL: order_ref = %0d", order_ref);
    if (buy_sell !== "B") $display("FAIL: buy_sell = %s", buy_sell);
    if (shares !== 32'd100) $display("FAIL: shares = %0d", shares);
    if (stock_symbol !== {"A", "A", "P", "L", " ", " ", " ", " "})
      $display("FAIL: stock_symbol = %s", stock_symbol);
    if (price !== 32'd100000) $display("FAIL: price = %0d", price);
    if (frame_error !== 1'b0) $display("FAIL: frame_error asserted");

    if (msg_valid && msg_type == "A" && stock_locate == 16'd5 &&
            tracking_number == 16'd42 && order_ref == 64'd999 &&
            buy_sell == "B" && shares == 32'd100 && price == 32'd100000 &&
            !frame_error)
      $display("PASS: Add Order decoded correctly");

    // ---- three Add Orders with no gap ----
    @(posedge clk);
    msg_count  = 0;
    error_seen = 1'b0;

    send_back_to_back(3);
    repeat (4) @(posedge clk);

    if (msg_count == 3 && !error_seen && price == 32'd100000 && shares == 32'd100)
      $display("PASS: 3 back-to-back messages decoded");
    else
      $display("FAIL: back-to-back — msg_count=%0d error_seen=%0b price=%0d shares=%0d",
               msg_count, error_seen, price, shares);

    // ---- undecoded types interleaved with a real Add Order ----
    @(posedge clk);
    msg_count  = 0;
    error_seen = 1'b0;

    send_skippable("S", 12);
    send_skippable("R", 39);
    send_skippable("I", 50);
    for (int i = 0; i < 36; i++) begin
      @(negedge clk);
      drv_byte = test_frame[i];
    end
    @(negedge clk);
    drv_valid  = 1'b0;
    repeat (4) @(posedge clk);

    if (msg_count == 1 && !error_seen && price == 32'd100000 && shares == 32'd100 &&
            stock_symbol == {"A", "A", "P", "L", " ", " ", " ", " "})
      $display("PASS: S/R/I skipped, Add Order still aligned");
    else
      $display("FAIL: skip — msg_count=%0d error_seen=%0b price=%0d symbol=%s",
               msg_count, error_seen, price, stock_symbol);

    // ---- file format: length-prefixed stream through the framer ----
    @(posedge clk);
    use_framer    = 1'b1;
    msg_count     = 0;
    error_seen    = 1'b0;
    mismatch_seen = 1'b0;

    send_framed("S", 12, 12);
    send_framed("R", 39, 39);
    send_framed("A", 36, 36);
    send_framed("D", 19, 19);
    send_framed("A", 36, 36);
    @(negedge clk);
    drv_valid = 1'b0;
    repeat (4) @(posedge clk);

    if (msg_count == 2 && !error_seen && !mismatch_seen && price == 32'd100000 &&
            stock_symbol == {"A", "A", "P", "L", " ", " ", " ", " "})
      $display("PASS: length prefixes stripped, 2 Add Orders decoded");
    else
      $display("FAIL: framer — msg_count=%0d error=%0b mismatch=%0b price=%0d",
               msg_count, error_seen, mismatch_seen, price);

    // ---- prefix that disagrees with the type byte ----
    @(posedge clk);
    mismatch_seen = 1'b0;

    send_framed("A", 40, 40);  // 'A' is 36 bytes, transport claims 40
    @(negedge clk);
    drv_valid = 1'b0;
    repeat (4) @(posedge clk);

    if (mismatch_seen) $display("PASS: length mismatch flagged");
    else $display("FAIL: length mismatch not flagged");

    #20 $finish;
  end

endmodule
