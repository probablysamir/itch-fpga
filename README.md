# itch-fpga

A SystemVerilog parser for a subset of NASDAQ TotalView-ITCH 5.0, intended for
FPGA market-data ingest. It takes one byte per clock cycle and emits decoded
message fields in parallel.

Three message types are decoded into output fields:

| Type | Message                            | Length   |
| ---- | ---------------------------------- | -------- |
| `A`  | Add Order (No MPID Attribution)    | 36 bytes |
| `E`  | Order Executed                     | 31 bytes |
| `X`  | Order Cancel                       | 23 bytes |

The remaining ITCH 5.0 types are recognized by length and skipped, which is what
keeps the parser aligned on a real feed where roughly nine bytes in ten belong to
messages it does not decode:

| Type | Message                       | Len | Type | Message                    | Len |
| ---- | ----------------------------- | --- | ---- | -------------------------- | --- |
| `S`  | System Event                  | 12  | `F`  | Add Order with MPID        | 40  |
| `R`  | Stock Directory               | 39  | `C`  | Order Executed With Price  | 36  |
| `H`  | Stock Trading Action          | 25  | `D`  | Order Delete               | 19  |
| `Y`  | Reg SHO Restriction           | 20  | `U`  | Order Replace              | 35  |
| `L`  | Market Participant Position   | 26  | `P`  | Trade (Non-Cross)          | 44  |
| `V`  | MWCB Decline Level            | 35  | `Q`  | Cross Trade                | 40  |
| `W`  | MWCB Status                   | 12  | `B`  | Broken Trade               | 19  |
| `K`  | IPO Quoting Period Update     | 28  | `I`  | NOII                       | 50  |
| `J`  | LULD Auction Collar           | 35  | `N`  | RPII                       | 20  |
| `h`  | Operational Halt              | 21  | `O`  | Direct Listing Cap. Raise  | 48  |

`frame_error` is raised only by a byte that is not any ITCH 5.0 message type,
which on an aligned stream should never happen.

## Build and run

Requires [Icarus Verilog](https://steveicarus.github.io/iverilog/) and, for
linting, [Verilator](https://verilator.org/).

```
make run     # build with iverilog, run the testbench
make lint    # verilator --lint-only over the parser
make clean   # remove sim binary and VCD
```

`make run` prints five `PASS` lines on success:

```
PASS: Add Order decoded correctly
PASS: 3 back-to-back messages decoded
PASS: S/R/I skipped, Add Order still aligned
PASS: length prefixes stripped, 2 Add Orders decoded
PASS: length mismatch flagged
```

It also writes `itch_parser.vcd`, viewable in GTKWave or Surfer. The frame buffer
is dumped word by word, since `$dumpvars` skips arrays by default.

## Interface

```systemverilog
module itch_parser (
    input  logic        clk,
    input  logic        rst,          // asynchronous, active high
    input  logic [ 7:0] byte_in,
    input  logic        byte_valid,
    output logic        msg_valid,
    output logic [ 7:0] msg_type,
    output logic [15:0] stock_locate,
    output logic [15:0] tracking_number,
    output logic [47:0] timestamp,
    output logic [63:0] order_ref,
    output logic [ 7:0] buy_sell,
    output logic [31:0] shares,
    output logic [63:0] stock_symbol,
    output logic [31:0] price,
    output logic [63:0] match_number,
    output logic        frame_error
);
```

Assert `byte_valid` for one cycle per byte, message bytes in order starting at
offset 0. `msg_valid` pulses high for one cycle once a full message has been
decoded; all output fields are registered and hold their values from that cycle
until the next `msg_valid`.

`byte_valid` may stay high indefinitely, since a 36-byte Add Order consumes
exactly 36 cycles with no gap required. It may also drop at any point, including
mid-message, in which case the parser waits. There is no backpressure: a byte presented while
`byte_valid` is high is consumed that cycle or not at all. Skipped messages
consume bytes at the same rate but never pulse `msg_valid`.

Which outputs carry meaning depends on `msg_type`:

| Output            | `A` | `E` | `X` |
| ----------------- | --- | --- | --- |
| `stock_locate`    | yes | yes | yes |
| `tracking_number` | yes | yes | yes |
| `timestamp`       | yes | yes | yes |
| `order_ref`       | yes | yes | yes |
| `shares`          | yes | yes | yes |
| `buy_sell`        | yes | —   | —   |
| `stock_symbol`    | yes | —   | —   |
| `price`           | yes | —   | —   |
| `match_number`    | —   | yes | —   |

`shares` is Shares, Executed Shares, or Cancelled Shares depending on the type.
Fields marked `—` retain whatever the last message that did populate them left
behind, so gate on `msg_type` before using them.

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

## Message layout

All integer fields are big-endian. Offsets below are byte offsets from the
message type byte, which is how the parser indexes its frame buffer.

The first 19 bytes are identical across all three decoded types:

| Offset | Size | Field                  |
| ------ | ---- | ---------------------- |
| 0      | 1    | Message Type           |
| 1      | 2    | Stock Locate           |
| 3      | 2    | Tracking Number        |
| 5      | 6    | Timestamp (ns since midnight) |
| 11     | 8    | Order Reference Number |

Type-specific remainder:

```
'A' Add Order (36 bytes)
  19   1   Buy/Sell Indicator ('B' or 'S')
  20   4   Shares
  24   8   Stock (ASCII, right-padded with spaces)
  32   4   Price (4 implied decimal places)

'E' Order Executed (31 bytes)
  19   4   Executed Shares
  23   8   Match Number

'X' Order Cancel (23 bytes)
  19   4   Cancelled Shares
```

Price is a fixed-point integer with four implied decimals, so `100000` means
$10.0000.

## How it works

```mermaid
stateDiagram-v2
    direction LR
    [*] --> IDLE
    IDLE --> CAPTURE: A / E / X
    CAPTURE --> DECODE: last byte
    DECODE --> CAPTURE: next is A/E/X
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

`CAPTURE` fills the 36-byte frame buffer until the expected length is reached.
`DECODE` then slices the buffer into the output registers and pulses `msg_valid`.

`DECODE` makes the same three-way choice `IDLE` does. Back-to-back messages leave
no idle cycle, so the byte arriving during `DECODE` is already the next message's
type byte; treating it otherwise would drop it, and dropping one byte costs the
byte alignment permanently.

`SKIP` counts the message length away without writing the frame buffer. This is
what makes the parser usable on a real feed: a trading day opens with a `System
Event` and thousands of `Stock Directory` messages, and without `SKIP` the first
one desynchronizes the stream. Since it never buffers, the frame buffer stays 36
bytes wide even though `I` messages are 50.

`ERROR` asserts `frame_error`, discards one byte, and retries the next as a type.
That resync is a guess. ITCH carries no sync markers, so there is nothing to
search for. Sequence numbers in the transport layer are the real answer, and this
module does not see them.

## Limitations

- **Framing only goes as far as the length prefix.** `itch_framer` handles the
  2-byte length that precedes each message, which is enough for a NASDAQ daily
  file. It does not handle the MoldUDP64 session header or SoupBinTCP.
- **No loss detection.** ITCH ships over UDP multicast, where dropped packets are
  normal. The transport carries sequence numbers for this; the parser never sees
  them, so a gap in the stream is indistinguishable from valid data.
- **Resync is a guess.** `ERROR` discards one byte at a time and hopes. `A`, `E`
  and `X` are `0x41`, `0x45` and `0x58`, all common bytes inside ticker symbols
  and prices, so a desynchronized parser will find false matches and emit
  plausible-looking messages that never happened.
- **Testbench covers `A` only.** Back-to-back streaming and skipping are tested,
  but the `E` and `X` decode paths are written and never exercised.
- **Not throughput-optimized.** One byte per cycle caps the design at roughly
  1.25 Gbps behind a 156.25 MHz clock. Saturating a 10G link needs eight bytes
  per cycle, which is a different design: messages start at any byte lane and the
  decoder becomes a pile of barrel shifters.

## Reference

[NASDAQ TotalView-ITCH 5.0 specification](https://www.nasdaqtrader.com/content/technicalsupport/specifications/dataproducts/NQTVITCHspecification.pdf)
