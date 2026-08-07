# itch-fpga

A SystemVerilog parser for a subset of NASDAQ TotalView-ITCH 5.0, intended for
FPGA market-data ingest. It takes one byte per clock cycle and emits decoded
message fields in parallel.

Supported message types:

| Type | Message                            | Length   |
| ---- | ---------------------------------- | -------- |
| `A`  | Add Order (No MPID Attribution)    | 36 bytes |
| `E`  | Order Executed                     | 31 bytes |
| `X`  | Order Cancel                       | 23 bytes |

Anything else raises `frame_error`.

## Build and run

Requires [Icarus Verilog](https://steveicarus.github.io/iverilog/) and, for
linting, [Verilator](https://verilator.org/).

```
make run     # build with iverilog, run the testbench
make lint    # verilator --lint-only over the parser
make clean   # remove sim binary and VCD
```

`make run` prints `PASS: Add Order decoded correctly` on success. It also writes
`itch_parser.vcd`, viewable in GTKWave or Surfer.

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

## Message layout

All integer fields are big-endian. Offsets below are byte offsets from the
message type byte, which is how the parser indexes its frame buffer.

The first 19 bytes are identical across all three supported types:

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
    [*] --> IDLE
    IDLE --> CAPTURE: byte_valid, known type
    IDLE --> ERROR: byte_valid, unknown type
    CAPTURE --> CAPTURE: byte_valid
    CAPTURE --> DECODE: last byte captured
    DECODE --> IDLE: msg_valid pulses
    ERROR --> IDLE: byte_valid
```

`IDLE` latches the type byte and looks up the expected message length. `CAPTURE`
fills a 36-byte frame buffer until that length is reached. `DECODE` slices the
buffer into the output registers and pulses `msg_valid`.

On an unrecognized type byte the FSM asserts `frame_error` and sits in `ERROR`.
It resyncs on the next `byte_valid`, discarding that byte and treating the one
after it as a fresh message type. This is a crude resync: a garbled stream can
burn several bytes before it lands on a real message boundary.

## Limitations

- **Needs one idle cycle between messages.** `DECODE` occupies a full clock
  cycle and does not sample `byte_valid`, so a byte arriving during it is lost.
  Do not stream messages back to back at one byte per cycle without a gap.
- **No transport framing.** Real ITCH feeds arrive wrapped in MoldUDP64 or
  SoupBinTCP, which prefix each message with a 2-byte length. This module expects
  that layer to already be stripped, and does not use the length prefix to
  cross-check the type-derived length.
- **Three message types only.** The rest of ITCH 5.0 (`S`, `R`, `H`, `Y`, `P`,
  `C`, `U`, `D`, `Q`, `B`, `I`, and the MPID variant `F`) is unhandled and will
  trip `frame_error`.
- **Testbench covers `A` only.** The `E` and `X` decode paths are written but not
  yet exercised.
- **Not throughput-optimized.** One byte per cycle means a 36-byte Add Order
  takes 38 cycles end to end. A wider datapath would be the obvious next step.

## Reference

[NASDAQ TotalView-ITCH 5.0 specification](https://www.nasdaqtrader.com/content/technicalsupport/specifications/dataproducts/NQTVITCHspecification.pdf)
