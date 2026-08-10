// Async assert, sync release. Asserting without a clock matters at
// power-up; releasing without one just lands some flops a cycle
// behind the rest. Framer and parser leaving reset on different
// cycles means they disagree about the message boundary all session.
//
// First flop absorbs the metastability, second one reads it a cycle
// later.

module itch_reset_sync (
    input  logic clk,
    input  logic rst_in,
    output logic rst_out
);

  logic [1:0] sync;

  always_ff @(posedge clk or posedge rst_in) begin
    if (rst_in) sync <= 2'b11;
    else sync <= {sync[0], 1'b0};
  end

  assign rst_out = sync[1];

endmodule
