// Message geometry shared by the framer and the parser. Kept in
// one place so the transport length and the type-derived length
// can be compared without two tables drifting apart.

package itch_pkg;

  // Every ITCH 5.0 message length, including the type byte.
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

  // The set an order book needs: adds, executions, cancels, deletes,
  // replaces, plus both trade messages. Everything else is skipped.
  function automatic logic decodes(input logic [7:0] t);
    decodes = (t == "A") || (t == "F") || (t == "E") || (t == "C") || (t == "X") ||
              (t == "D") || (t == "U") || (t == "P") || (t == "Q");
  endfunction

endpackage
