# itch-fpga

A SystemVerilog decoder for NASDAQ TotalView-ITCH 5.0 messages. It takes one
byte per clock cycle and emits decoded message fields in parallel.

It decodes every message that moves an order book, plus both trade messages:

| Type | Message                          | Len | Type | Message                   | Len |
| ---- | -------------------------------- | --- | ---- | ------------------------- | --- |
| `A`  | Add Order (No MPID Attribution)  | 36  | `D`  | Order Delete              | 19  |
| `F`  | Add Order with MPID              | 40  | `U`  | Order Replace             | 35  |
| `E`  | Order Executed                   | 31  | `P`  | Trade (Non-Cross)         | 44  |
| `C`  | Order Executed With Price        | 36  | `Q`  | Cross Trade               | 40  |
| `X`  | Order Cancel                     | 23  |      |                           |     |

Over a full trading session that is 264,478,375 of 268,744,780 messages, or 98%.
All nine are confirmed against real data, see below.

The remaining ITCH 5.0 types are recognized by length and skipped, which is what
keeps the parser aligned on the rest of the feed:

| Type | Message                       | Len | Type | Message                    | Len |
| ---- | ----------------------------- | --- | ---- | -------------------------- | --- |
| `S`  | System Event                  | 12  | `J`  | LULD Auction Collar        | 35  |
| `R`  | Stock Directory               | 39  | `h`  | Operational Halt           | 21  |
| `H`  | Stock Trading Action          | 25  | `B`  | Broken Trade               | 19  |
| `Y`  | Reg SHO Restriction           | 20  | `I`  | NOII                       | 50  |
| `L`  | Market Participant Position   | 26  | `N`  | RPII                       | 20  |
| `V`  | MWCB Decline Level            | 35  | `O`  | Direct Listing Cap. Raise  | 48  |
| `W`  | MWCB Status                   | 12  |      |                            |     |
| `K`  | IPO Quoting Period Update     | 28  |      |                            |     |

`frame_error` is raised only by a byte that is not any ITCH 5.0 message type,
which on an aligned stream should never happen.

## Build and run

Requires [Icarus Verilog](https://steveicarus.github.io/iverilog/) for the
directed testbenches and [Verilator](https://verilator.org/) for linting and for
anything that reads a capture.

```
make run             # build with iverilog, run the parser and book testbenches
make check           # diff the parser against a Python model on real NASDAQ data
make check-book      # same for the order book
make check-full      # parser, over a whole trading session
make check-book-full # book, over a whole trading session
make lint            # verilator --lint-only over every module
make clean           # remove sim binaries, VCD and diff output
```

`make run` prints the parser's eight checks:

```
PASS: msg_valid 1 cycle after the last byte
PASS: Add Order decoded correctly
PASS: 3 back-to-back messages decoded
PASS: S/R/I skipped, Add Order still aligned
PASS: length prefixes stripped, 2 Add Orders and a Delete decoded
PASS: length mismatch flagged
PASS: Order Executed With Price decoded correctly
PASS: Cross Trade decoded, order_ref untouched
```

then the book's nine:

```
PASS: bids ranked high to low
PASS: ask side independent of bid side
PASS: two orders at one price aggregate
PASS: delete empties a level and promotes the next
PASS: cancel and execute reduce the resting order
PASS: replace moves the order and keeps its side
PASS: unknown reference flagged
PASS: sub-tick price flagged
PASS: order table collision flagged
```

It also writes `itch_parser.vcd`, viewable in GTKWave or Surfer. The frame buffer
is dumped word by word, since `$dumpvars` skips arrays by default.

## Checking against real NASDAQ data

`make check` downloads a slice of a real NASDAQ TotalView-ITCH session, runs it
through the RTL and through a Python reference decoder, and diffs the two.

```
make check
open.itch:  RTL matches reference (0 messages)
trade.itch: RTL matches reference (32552 messages)
```

NASDAQ publishes full-day captures at
[emi.nasdaq.com](https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/). They are several GB
gzipped, so `tools/itch_slice.py` streams one and stops early. It cuts two
windows, both on message boundaries:

| Slice | Contents | Exercises |
| ----- | -------- | --------- |
| `open.itch` | `S`, `R`, `H`, `Y`, `L` | the skip path, since none of these decode |
| `trade.itch` | `A`, `D`, `X`, `U`, `E`, `F`, `P` | the decode path |

Two slices are needed because a session opens with a System Event and roughly
8,900 Stock Directory messages. Real order traffic does not begin until about
6.8 MB in, so a slice taken from the front contains no `A` messages at all.

`itch_ref.py` prints a per-type tally to stderr, so the coverage above is
measured rather than assumed:

```
33340 messages, 32552 decoded (A=14789 D=11085 E=38 F=36 P=7 U=1267 X=5330)
```

Seven of the nine decoded types appear in this window. `C` and `Q` do not, since
cross trades happen at the auctions and the slice is cut from the pre-open. Both
are covered by the full-session run below and by directed tests in
`itch_parser_tb.sv`.

### A whole session

`make check-full` runs the same comparison over an entire trading day. Two
things have to change at that scale. Icarus manages 0.22 MB/s, which turns a
12 GB session into roughly fifteen hours, so this target compiles
`itch_file_tb.sv` with Verilator instead and gets 2.8 MB/s, about 73 minutes.
It is the same testbench, so there is still one copy of the output format
rather than a second one in C++.

The other change is the comparison itself. A session decodes a few hundred
million messages, so writing both sides out and diffing them would mean tens of
gigabytes of text. Instead both sides stream from one gzip in parallel and are
compared by SHA-256 of their output, with the per-type tallies printed
alongside. Against 30 December 2019:

```
make check-full
streaming 3.3G through RTL and reference, in parallel
268744780 messages, 264478375 decoded
  (A=117145568 C=99917 D=114360997 E=5722824 F=1485888
   P=1218602 Q=17836 U=21639067 X=2787676)
/dev/stdin: 264478375 decoded, 0 frame_error, 0 length_mismatch
full session: RTL matches reference, sha256 bf7ae3592ee2e46c
```

Every one of the nine decoded types appears, so all nine are confirmed against
real data rather than only against directed tests. 264 million messages
decoded, byte-identical to the reference, with no frame error and no length
mismatch anywhere in the session.

The skipped types are what the other 4.3 million messages are, and they are why
`SKIP` exists rather than being an optimization: `I` (NOII) alone accounts for
4,024,315 of them, and a parser that could not step over those would lose
alignment in the first second of the auction.

The download is 3.3 GB gzipped and is kept, not the ~12 GB expansion. Point it
at another session with `make check-full NASDAQ_URL=...`.

The length prefix doubles as a check on the parser's own length table. Across
268.7 million real messages, a whole session, the prefix and `len_for_type`
agreed every time.

## Interface

```systemverilog
module itch_parser (
    input  logic        clk,
    input  logic        rst,          // active high, see itch_reset_sync
    input  logic [ 7:0] byte_in,
    input  logic        byte_valid,
    output logic        msg_valid,
    output logic [ 7:0] msg_type,
    output logic [15:0] stock_locate,
    output logic [15:0] tracking_number,
    output logic [47:0] timestamp,
    output logic [63:0] order_ref,
    output logic [63:0] new_order_ref,
    output logic [ 7:0] buy_sell,
    output logic [63:0] shares,
    output logic [63:0] stock_symbol,
    output logic [31:0] price,
    output logic [63:0] match_number,
    output logic [31:0] attribution,
    output logic [ 7:0] printable,
    output logic [ 7:0] cross_type,
    output logic        frame_error
);
```

Assert `byte_valid` for one cycle per byte, message bytes in order starting at
offset 0. `msg_valid` pulses high for one cycle once a full message has been
decoded; all output fields are registered and hold their values from that cycle
until the next `msg_valid`.

Latency from the clock edge that consumes a message's last byte to valid
outputs is one cycle, 6.4 ns at 156.25 MHz. `DECODE` reads the frame
buffer and registers the fields in the same edge that raises `msg_valid`, so
there is no separate output stage. `make run` asserts this, so a pipeline stage
added later shows up as a failure rather than a silent regression.

`byte_valid` may stay high indefinitely, since a 36-byte Add Order consumes
exactly 36 cycles with no gap required. It may also drop at any point, including
mid-message, in which case the parser waits. There is no backpressure: a byte presented while
`byte_valid` is high is consumed that cycle or not at all. Skipped messages
consume bytes at the same rate but never pulse `msg_valid`.

Which outputs carry meaning depends on `msg_type`:

| Output            | `A` | `F` | `E` | `C` | `X` | `D` | `U` | `P` | `Q` |
| ----------------- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `stock_locate`    | yes | yes | yes | yes | yes | yes | yes | yes | yes |
| `tracking_number` | yes | yes | yes | yes | yes | yes | yes | yes | yes |
| `timestamp`       | yes | yes | yes | yes | yes | yes | yes | yes | yes |
| `order_ref`       | yes | yes | yes | yes | yes | yes | yes | yes | —   |
| `shares`          | yes | yes | yes | yes | yes | —   | yes | yes | yes |
| `price`           | yes | yes | —   | yes | —   | —   | yes | yes | yes |
| `buy_sell`        | yes | yes | —   | —   | —   | —   | —   | yes | —   |
| `stock_symbol`    | yes | yes | —   | —   | —   | —   | —   | yes | yes |
| `match_number`    | —   | —   | yes | yes | —   | —   | —   | yes | yes |
| `new_order_ref`   | —   | —   | —   | —   | —   | —   | yes | —   | —   |
| `attribution`     | —   | yes | —   | —   | —   | —   | —   | —   | —   |
| `printable`       | —   | —   | —   | yes | —   | —   | —   | —   | —   |
| `cross_type`      | —   | —   | —   | —   | —   | —   | —   | —   | yes |

`shares` is Shares, Executed Shares or Cancelled Shares depending on the type.
It is 64 bits because `Q` carries an 8-byte share count where every other type
uses 4. On `U` the pair is `order_ref` for the order being replaced and
`new_order_ref` for the one taking its place. Fields marked `—` retain whatever
the last message that did populate them left behind, so gate on `msg_type`
before using them.

## Length prefixes

A NASDAQ daily file is not a bare byte stream. Each message is preceded by a
2-byte big-endian length:

```
┌────┬──────────────┬────┬────────────────────────┬────┬─────────
│ 00 │  S message   │ 00 │      R message         │ 00 │  R ...
│ 0C │   12 bytes   │ 27 │      39 bytes          │ 27 │
└────┴──────────────┴────┴────────────────────────┴────┴─────────
```

`itch_framer` consumes those two bytes and passes the payload through untouched:

```systemverilog
module itch_framer (
    input  logic       clk,
    input  logic       rst,
    input  logic [7:0] byte_in,
    input  logic       byte_valid,
    output logic [7:0] byte_out,
    output logic       byte_out_valid,
    output logic       length_mismatch
);
```

Wire `byte_out`/`byte_out_valid` to the parser's `byte_in`/`byte_valid`. The
payload is combinational passthrough, so the only cost is the two prefix cycles.

`length_mismatch` pulses when the prefix disagrees with the length implied by the
type byte. The parser derives length from the type; the transport states it
outright. When two independent sources disagree, the stream is not where the
transport thinks it is, and this is the only loss-of-sync signal available to a
parser that cannot see sequence numbers.

## Reset

Both modules reset asynchronously, so they clear the instant `rst` rises whether
or not a clock is running. Releasing asynchronously is the dangerous half: if
`rst` falls close to a clock edge it violates recovery and removal on some flops
and not others, and the framer and the parser can leave reset on different
cycles. They then disagree about where the message boundary is for the rest of
the session, which looks exactly like the misalignment `SKIP` exists to prevent.

`itch_reset_sync` asserts asynchronously and releases on a clock edge, so every
flop downstream sees one release edge. Drive both modules from its output:

```systemverilog
itch_reset_sync rsync (.clk(clk), .rst_in(rst_in), .rst_out(rst));
```

Two flops rather than one because the first can go metastable when `rst_in`
releases inside the window, and the second gives it a cycle to settle. No
simulator can find this class of bug: a testbench always releases reset at a
clean time, and neither Icarus nor Verilator models recovery and removal.

## Message layout

All integer fields are big-endian. Offsets below are byte offsets from the
message type byte, which is how the parser indexes its frame buffer.

The first 19 bytes are identical across every decoded type but `Q`:

| Offset | Size | Field                  |
| ------ | ---- | ---------------------- |
| 0      | 1    | Message Type           |
| 1      | 2    | Stock Locate           |
| 3      | 2    | Tracking Number        |
| 5      | 6    | Timestamp (ns since midnight) |
| 11     | 8    | Order Reference Number |

`Q` shares only the first 11 bytes. A cross trade has no order reference, and
offset 11 is where it puts an 8-byte share count instead.

Type-specific remainder. `F` is `A` plus an MPID, `P` is `A` plus a match
number, and `C` is `E` plus a printable flag and an execution price. The decode
is grouped that way in the RTL:

```
'A' Add Order (36 bytes)
  19   1   Buy/Sell Indicator ('B' or 'S')
  20   4   Shares
  24   8   Stock (ASCII, right-padded with spaces)
  32   4   Price (4 implied decimal places)

'F' Add Order with MPID (40 bytes)
  19..35   as 'A'
  36   4   Attribution (MPID, ASCII)

'E' Order Executed (31 bytes)
  19   4   Executed Shares
  23   8   Match Number

'C' Order Executed With Price (36 bytes)
  19..30   as 'E'
  31   1   Printable ('Y' or 'N')
  32   4   Execution Price

'X' Order Cancel (23 bytes)
  19   4   Cancelled Shares

'D' Order Delete (19 bytes)
           header only

'U' Order Replace (35 bytes)
  19   8   New Order Reference Number
  27   4   Shares
  31   4   Price

'P' Trade, Non-Cross (44 bytes)
  19..35   as 'A'
  36   8   Match Number

'Q' Cross Trade (40 bytes)
  11   8   Shares            <- not an order reference
  19   8   Stock
  27   4   Cross Price
  31   8   Match Number
  39   1   Cross Type ('O' opening, 'C' closing, 'H' halt, 'I' intraday)
```

On `U` the header's Order Reference Number is the original order, the one being
replaced. Price is a fixed-point integer with four implied decimals, so `100000`
means $10.0000.

## How it works

```mermaid
stateDiagram-v2
    direction LR
    [*] --> IDLE
    IDLE --> CAPTURE: decoded type
    CAPTURE --> DECODE: last byte
    DECODE --> CAPTURE: next is decoded
    DECODE --> SKIP: next is other
    DECODE --> IDLE: no byte waiting
    IDLE --> SKIP: other type
    SKIP --> IDLE: length reached
    IDLE --> ERROR: not a type
    ERROR --> IDLE: byte dropped
```

`CAPTURE` and `SKIP` each stay put while bytes keep arriving, one byte per cycle,
and move on only when the expected length is reached. Those self-transitions are
left off the diagram to keep it readable.

`IDLE` latches the type byte and looks up its length. That length decides the
next state: decodable types go to `CAPTURE`, other ITCH types to `SKIP`, and a
length of zero, meaning the byte is not an ITCH type at all, sends it to
`ERROR`.

`CAPTURE` fills the 44-byte frame buffer until the expected length is reached.
`DECODE` then slices the buffer into the output registers and pulses `msg_valid`.
The slicing goes through `be16`/`be32`/`be48`/`be64` helpers that read the buffer
at a byte offset, so the decode reads line by line against the spec's
offset/size table.

`DECODE` makes the same three-way choice `IDLE` does. Back-to-back messages leave
no idle cycle, so the byte arriving during `DECODE` is already the next message's
type byte; treating it otherwise would drop it, and dropping one byte costs the
byte alignment permanently.

`SKIP` counts the message length away without writing the frame buffer. This is
what makes the parser usable on a real feed: a trading day opens with a `System
Event` and thousands of `Stock Directory` messages, and without `SKIP` the first
one desynchronizes the stream. Since it never buffers, the frame buffer stays 44
bytes wide, the length of `P` and the longest decoded type, even though `I`
messages are 50.

`ERROR` asserts `frame_error`, discards one byte, and retries the next as a type.
That resync is a guess. ITCH carries no sync markers, so there is nothing to
search for. Sequence numbers in the transport layer are the real answer, and this
module does not see them.

## Order book

`itch_book` maintains a book for one symbol from the parser's outputs and emits
the best `NLevels` prices and sizes on each side.

Only `A` and `F` carry a side and a price. Every message after that names an
order by its 8-byte reference and nothing else, so the book cannot remove
anything until it recalls what the resting order was. That is the order table,
and it is where the memory goes: a direct-mapped array on the low bits of
`order_ref`, holding the full reference as a tag alongside the side, the ladder
bin and the remaining shares.

The ladder is indexed by price, one bin per tick, so the best bid is the highest
occupied bin and the best ask the lowest. A priority encoder over the occupancy
bitmap answers both in one level of logic. Hashing the price would pack the bins
tighter and be useless, because the encoder needs price order.

```
parser --> locate filter --> order table --> price ladder --> priority encode --> N levels
```

Four conditions are reported rather than swallowed:

| Signal | Meaning |
| ------------- | ------------------------------------------------------- |
| `collision` | table slot already held by a different order, add dropped |
| `unknown_ref` | reference never added, or lost to an earlier collision |
| `bad_price` | outside the ladder, or not on a tick boundary |
| `overrun` | a message arrived while the book was still working |

An update costs `NLevels + 4` cycles, two more for `U` since a replace is a
delete followed by an add. The shortest ITCH message is `D` at 19 bytes, so the
parser cannot outrun the book below about `NLevels` of 14. `overrun` counts it if
that estimate is ever wrong.

`make check-book` runs the same capture through the RTL and through
`tools/itch_book_ref.py` and diffs the two. The Python model deliberately carries
the same finite order table and the same ladder bounds as the hardware, so a
mismatch means the RTL is wrong rather than that the hardware ran out of room.
On the trade slice both sides produce 1901 identical updates and agree on all
four counters: 3 collisions, 11 unknown references, no bad prices, no overruns.

The 11 unknown references start before the cut and are deleted inside it.

Both book targets run under Verilator rather than Icarus. Icarus manages
0.016 MB/s on this design against Verilator's 2.1 MB/s, because the ladder
occupancy bitmaps are thousands of bits wide and it copies them on every event.
The directed testbench is small enough that it stays on Icarus.

## Limitations

Framing only goes as far as the length prefix. `itch_framer` handles the 2-byte
length that precedes each message, which is enough for a NASDAQ daily file. It
does not handle the MoldUDP64 session header or SoupBinTCP.

There is no loss detection. ITCH ships over UDP multicast, where dropped packets
are normal. The transport carries sequence numbers for this; the parser never
sees them, so a gap in the stream is indistinguishable from valid data.

Resync is a guess. `ERROR` discards one byte at a time and hopes. The decoded
type bytes are all common values inside ticker symbols and prices, so a
desynchronized parser will find false matches and emit plausible-looking
messages that never happened.

Five lengths are unconfirmed by data. Only 18 of the 23 ITCH 5.0 types occur in
a full session, so `length_mismatch` can only have vouched for those 18. `W`
(MWCB Status), `h` (Operational Halt), `B` (Broken Trade), `N` (RPII) and `O`
(Direct Listing with Capital Raise) never appeared, and their entries in
`len_for_type` rest on the specification alone. They are all rare by nature:
circuit breakers, halts and busted trades only show up on days when something
goes wrong.

The book tracks one symbol. `TargetLocate` picks it, and everything else is
filtered out. Widening to all symbols is not a parameter change: roughly 9,000
locates appear in a session, and a ladder each is far past the block RAM on a
mid-range part, so the ladders would have to be allocated to active symbols
rather than reserved.

Order table collisions drop the add. The tag check means they are counted rather
than silently wrong, but a dropped add leaves the book short by that order for as
long as it rests. On the trade slice that is 3 adds out of 712 with 8,192 slots.
A set-associative table or a small victim buffer would cut it; neither is here.

Nothing here is throughput-optimized. One byte per cycle caps the design at
roughly 1.25 Gbps behind a 156.25 MHz clock. Saturating a 10G link needs eight
bytes per cycle, which is a different design: messages start at any byte lane
and the decoder becomes a pile of barrel shifters.

None of it has been synthesized. Everything is simulation. The 156.25 MHz figure
is the rate a 10G MAC would hand bytes over at, not a measured Fmax, and there
are no LUT/FF numbers because no part has been targeted. Whether the frame
buffer and the 44-byte-wide decode multiplexers close timing at that clock is
unanswered until a real toolchain runs.

## Reference

[NASDAQ TotalView-ITCH 5.0 specification](https://www.nasdaqtrader.com/content/technicalsupport/specifications/dataproducts/NQTVITCHspecification.pdf)
